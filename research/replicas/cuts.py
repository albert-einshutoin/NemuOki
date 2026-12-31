"""Build equal-origin branches with a real kernel. Only synthetic local input."""
import json
from pathlib import Path
import subprocess
import sys

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "durable"))
from host import db, encode, session
from script.products.cli_io import decode, exchange


def step(child, engine, base, event_id, occurrence, kind, consumed=False):
    old = base["cut"]
    n = len(old["steps"])
    event = dict(kind=kind, id=event_id, consumed=consumed)
    if kind in ("timeout", "accepted"):
        event["operationRef"] = "op1"
    request = dict(schema="loop/step/v1", scopeRef="bench", workId="0", revision=f"v{n}",
                   requestId=f"r{n}", input=dict(event=event, snapshot=json.loads(old["snapshot"]),
                                               now="2026-12-31T00:00:00Z"))
    line = request if engine == "swift" else dict(request=request, saved=base["actor"])
    data = decode(exchange(child, (encode(line)+"\n").encode()))
    reply = data if engine == "swift" else data["reply"]
    output = reply["output"]
    entry = dict(request=encode(request), response=encode(reply), occurrence=occurrence)
    pending = old["pending"] + ([output["requestId"]] if output["request"] != "none" else [])
    cut = dict(work="0", steps=old["steps"]+[entry], snapshot=encode(output["state"]),
               consumed=old["consumed"]+([] if consumed else [occurrence]),
               pending=pending, delivered=old["delivered"])
    return dict(cut=cut, actor=data.get("snapshot"))


def acknowledge(row):
    cut = row["cut"]
    return dict(row, cut=dict(cut, delivered=cut["delivered"]+cut["pending"], pending=[]))


def branches(engine, cli):
    initial = dict(state="awaiting_result", operationRef="op1", remainingSteps=4)
    empty = dict(work="0", steps=[], snapshot=encode(initial), consumed=[], pending=[], delivered=[])
    command = [cli] if engine == "swift" else ["node", "research/durable/worker.cjs"]
    with session(command) as child:
        base = acknowledge(step(child, engine, dict(cut=empty, actor=None), "t", "first", "timeout"))
        rows = dict(base=base)
        for owner in ("a", "b"):
            plan = step(child, engine, base, owner, "alarm", "wake")
            settled = acknowledge(plan)
            rows[owner] = plan
            rows[owner+"Ack"] = settled
            rows[owner+"Next"] = step(child, engine, settled, "n", "next", "wake")
            rows[owner+"Cancel"] = step(child, engine, settled, "c", "stop", "cancel")
            rows[owner+"Late"] = step(child, engine, rows[owner+"Cancel"], "r", "result", "accepted")
            rows[owner+"Alias"] = step(child, engine, settled, "alias", "alarm", "wake", True)
    return rows


def local(path):
    conn = db(path)
    conn.execute("PRAGMA fullfsync=ON")
    conn.execute("PRAGMA wal_autocheckpoint=0")
    conn.executescript("""
        CREATE TABLE IF NOT EXISTS local(id INTEGER PRIMARY KEY, history TEXT, snapshot TEXT, actor TEXT);
        CREATE TABLE IF NOT EXISTS ledger(cause TEXT PRIMARY KEY);
        CREATE TABLE IF NOT EXISTS queue(delivery TEXT PRIMARY KEY, ack INTEGER);
    """)
    return conn


def save(conn, row):
    cut = row["cut"]
    conn.execute("INSERT OR REPLACE INTO local VALUES(1,?,?,?)",
                 (encode(cut["steps"]), cut["snapshot"], encode(row["actor"])))
    conn.execute("DELETE FROM ledger")
    conn.executemany("INSERT INTO ledger VALUES(?)", [(c,) for c in cut["consumed"]])
    conn.execute("DELETE FROM queue")
    conn.executemany("INSERT INTO queue VALUES(?,?)",
                     [(d, int(k=="delivered")) for k in ["delivered", "pending"] for d in cut[k]])


def load(conn):
    history, snapshot, actor = conn.execute("SELECT history,snapshot,actor FROM local WHERE id=1").fetchone()
    consumed = [c for c, in conn.execute("SELECT cause FROM ledger ORDER BY rowid")]
    pending, delivered = [], []
    for d, ack in conn.execute("SELECT delivery,ack FROM queue ORDER BY rowid"):
        (delivered if ack else pending).append(d)
    return dict(cut=dict(work="0", steps=json.loads(history), snapshot=snapshot, consumed=consumed,
                         pending=pending, delivered=delivered), actor=json.loads(actor))


def check(command, records):
    payload = "".join(encode(r)+"\n" for r in records).encode()
    result = subprocess.run([command], input=payload, stdout=subprocess.PIPE, check=True, timeout=20)
    lines = result.stdout.decode().splitlines()
    if len(lines) != len(records):
        raise ValueError("missing or excess audits")
    return lines


if __name__ == "__main__":
    import tempfile
    import os
    cli, auditor = sys.argv[1:]
    for engine in ("swift", "xstate"):
        rows = branches(engine, cli)
        with tempfile.TemporaryDirectory(dir=os.environ["TMPDIR"]) as tmp:
            stores = [local(Path(tmp)/f"{owner}.db") for owner in ("a","b")]
            for store, owner in zip(stores, ("a","b")):
                with store:
                    save(store, rows[owner])
            plans = [load(s)["cut"] for s in stores]
            for store in stores:
                store.close()
            print(encode(dict(engine=engine, checks=check(auditor,plans),
                              sameState=json.loads(plans[0]["snapshot"])==json.loads(plans[1]["snapshot"]),
                              deliveries=[p["pending"] for p in plans])))
