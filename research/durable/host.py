"""Disposable, local SQLite host for the E11 replay. All IDs and clocks are synthetic."""
import json
import os
from pathlib import Path
import sqlite3
import subprocess
import sys
from datetime import date, timedelta

sys.path.insert(0, str(Path(__file__).resolve().parents[2]))
from script.products.cli_io import decode, responses, session

BATCH = 128


def encode(obj):
    return json.dumps(obj, separators=(",", ":"))


def db(path):
    conn = sqlite3.connect(path, timeout=3)
    if conn.execute("PRAGMA journal_mode=WAL").fetchone()[0] != "wal":
        raise ValueError("WAL required")
    conn.execute("PRAGMA synchronous=FULL")
    return conn


def interrupt(actual, at):
    if actual == at:
        os._exit(73)  # Do not run SQLite or Python cleanup on a simulated crash.


class Host:
    def __init__(self, directory, engine, cli, audit, stable):
        self.engine = engine
        self.command = [cli] if engine == "swift" else ["node", "research/durable/worker.cjs"]
        self.audit = audit
        self.stable = stable
        self.h = db(directory / "host.db")
        self.r = db(directory / "receiver.db")
        self.sent = 0

    def initialize(self, cases):
        self.h.executescript("""
            CREATE TABLE jobs(work INTEGER PRIMARY KEY, rev INTEGER, state TEXT, saved TEXT,
                              outcome TEXT, observed INTEGER);
            CREATE TABLE journal(work INTEGER, rev INTEGER, cause TEXT, req TEXT, reply TEXT,
                                 PRIMARY KEY(work,rev));
            CREATE TABLE seen(work INTEGER, key TEXT, PRIMARY KEY(work,key));
            CREATE TABLE queue(work INTEGER, delivery TEXT, day INTEGER, ack INTEGER,
                               PRIMARY KEY(work,delivery));
        """)
        self.r.executescript("""
            CREATE TABLE evidence(work INTEGER PRIMARY KEY, day INTEGER, label TEXT);
            CREATE TABLE receipts(work INTEGER, delivery TEXT, day INTEGER, label TEXT,
                                  PRIMARY KEY(work,delivery));
        """)
        initial = encode(dict(state="awaiting_result", remainingSteps=4, operationRef="op1"))
        with self.r:
            self.r.executemany("INSERT INTO evidence VALUES(?,?,?)", cases)
        with self.h:
            self.h.executemany("INSERT INTO jobs VALUES(?,0,?,NULL,NULL,NULL)",
                               [(w, initial) for w, _, _ in cases])

    def plan(self, worker, day, kind, event_id, cause):
        condition = {
            "cancel": "outcome='cancelled' AND json_extract(state,'$.state') != 'done'",
            "accepted": "outcome IS NOT NULL AND json_extract(state,'$.operationRef') IS NOT NULL",
        }.get(kind, "outcome IS NULL")
        key = cause if self.stable else event_id
        stamp = str(date(2026, 1, 1) + timedelta(days=day)) + "T00:00:00Z"
        # Each batch reads one version. A competing commit invalidates the whole plan.
        tasks = self.h.execute(f"""SELECT work,rev,state,saved,EXISTS(
                SELECT 1 FROM seen WHERE seen.work=jobs.work AND key=?)
            FROM jobs WHERE {condition} ORDER BY work""", (key,)).fetchall()
        for offset in range(0, len(tasks), BATCH):
            batch = tasks[offset:offset+BATCH]
            requests, lines = [], []
            for work, rev, state, saved, seen in batch:
                event = dict(kind=kind, id=event_id, consumed=bool(seen))
                if kind in ("timeout", "accepted"):
                    event["operationRef"] = "op1"
                request = dict(schema="loop/step/v1", requestId=f"r{rev}", revision=f"v{rev}",
                               scopeRef="bench", workId=str(work),
                               input=dict(event=event, now=stamp, snapshot=json.loads(state)))
                requests.append(request)
                line = request if self.engine == "swift" else dict(request=request, saved=json.loads(saved) if saved else None)
                lines.append(encode(line) + "\n")
            replies = responses(worker, "".join(lines).encode(), len(batch))
            changes = []
            for task, request, reply in zip(batch, requests, replies):
                work, rev, _, _, seen = task
                data = decode(reply)
                frame = data if self.engine == "swift" else data["reply"]
                saved = None if self.engine == "swift" else encode(data["snapshot"])
                output = frame["output"]
                if frame != dict(schema=request["schema"], scopeRef="bench", workId=str(work),
                                  requestId=f"r{rev}", expectedRevision=f"v{rev}", output=output):
                    raise ValueError("wrong envelope")
                # Check every frame, including the baseline where the ledger says 'new'.
                prior = request["input"]["snapshot"]
                remaining = prior["remainingSteps"]
                emit = not seen and kind in ("wake", "timeout") and remaining > 0
                state = dict(remainingSteps=remaining-int(emit), operationRef="op1")
                if kind == "accepted":
                    del state["operationRef"]
                state["state"] = ("done" if kind in ("cancel", "accepted") else prior["state"]
                                  if seen else "reconciling" if emit else "paused")
                reason = ("duplicate" if seen else "accepted" if kind == "accepted" else
                          "exhausted" if state["state"] == "paused" else "unresolved")
                expected = dict(state=state, reason=reason, request="reconcile" if emit else "none")
                if emit:
                    expected["requestId"] = event_id + "/reconcile"
                if output != expected:
                    raise ValueError((output, expected))
                changes.append((work, rev, encode(state), saved, cause, encode(request), encode(frame),
                                None if seen else key, output.get("requestId"), day))
            yield changes

    def commit(self, changes, cut=None):
        with self.h:
            for work, rev, state, saved, cause, req, reply, fresh, delivery, day in changes:
                if self.h.execute("UPDATE jobs SET rev=rev+1,state=?,saved=? WHERE work=? AND rev=?",
                                  (state, saved, work, rev)).rowcount != 1:
                    raise ValueError("stale plan")
                self.h.execute("INSERT INTO journal VALUES(?,?,?,?,?)", (work, rev, cause, req, reply))
                if fresh:
                    self.h.execute("INSERT INTO seen VALUES(?,?)", (work, fresh))
                if delivery:
                    self.h.execute("INSERT INTO queue VALUES(?,?,?,0)", (work, delivery, day))
            interrupt(cut, "transaction")
        interrupt(cut, "committed")

    def step(self, worker, *event):
        for changes in self.plan(worker, *event):
            self.commit(changes)

    def drain(self, cut=None):
        pending = self.h.execute("SELECT work,delivery,day FROM queue WHERE ack=0 ORDER BY work").fetchall()
        with self.r:
            for work, delivery, day in pending:
                self.sent += 1
                self.r.execute("""INSERT INTO receipts
                    SELECT work,?,?,CASE WHEN day<=? AND label!='no_terminal' THEN label END
                    FROM evidence WHERE work=? ON CONFLICT(work,delivery) DO NOTHING""",
                    (delivery, day, day, work))
        interrupt(cut, "received")
        with self.h:
            for work, delivery, day in pending:
                actual, result = self.r.execute("SELECT day,label FROM receipts WHERE work=? AND delivery=?",
                                                (work, delivery)).fetchone()
                if actual != day:
                    raise ValueError("different query for same delivery")
                self.h.execute("UPDATE queue SET ack=1 WHERE work=? AND delivery=?", (work, delivery))
                if result:
                    self.h.execute("UPDATE jobs SET outcome=?, observed=? WHERE work=?", (result, day, work))

    def check(self, expect="ok"):
        records = []
        for w, rev, state, saved, outcome, observed in self.h.execute("SELECT * FROM jobs ORDER BY work"):
            if not rev:
                raise ValueError("missing journal")
            if self.engine != "swift":
                snapshot = json.loads(saved)
                context = snapshot["context"]
                value = snapshot["value"]
                phase = "done" if value in ("cancelled", "resolved") else value
                if (phase, context["remainingSteps"], context["operationRef"]) != (
                        json.loads(state)["state"], json.loads(state)["remainingSteps"],
                        json.loads(state).get("operationRef")):
                    raise ValueError("actor state mismatch")
            steps = [dict(occurrence=cause, request=q, response=a) for cause, q, a in self.h.execute(
                "SELECT cause,req,reply FROM journal WHERE work=? ORDER BY rev", (w,))]
            if len(steps) != rev:
                raise ValueError("missing steps")
            seen = [key for key, in self.h.execute("SELECT key FROM seen WHERE work=?", (w,))]
            pending, delivered = [], []
            confirmed = (None, None)
            for delivery, ack, day in self.h.execute("SELECT delivery,ack,day FROM queue WHERE work=?", (w,)):
                if ack:
                    receipt = self.r.execute("SELECT day,label FROM receipts WHERE work=? AND delivery=?",
                                             (w, delivery)).fetchone()
                    if not receipt or receipt[0] != day:
                        raise ValueError("missing receipt")
                    if receipt[1]:
                        confirmed = (receipt[1], day)
                (delivered if ack else pending).append(delivery)
            if confirmed != (outcome, observed):
                raise ValueError("incorrect evidence")
            records.append(encode(dict(work=str(w), snapshot=state, consumed=seen, pending=pending,
                                       delivered=delivered, steps=steps)))
        result = subprocess.run([self.audit], input=("\n".join(records)+"\n").encode(),
                                stdout=subprocess.PIPE, timeout=60, check=True)
        if result.stdout.decode().splitlines() != [expect]*len(records):
            raise ValueError(("unexpected audit", expect, result.stdout[:60]))
        return len(records)

    def cost(self):
        size = {}
        for name, conn in [("host", self.h), ("receiver", self.r)]:
            if conn.execute("PRAGMA integrity_check").fetchone() != ("ok",):
                raise ValueError("SQLite integrity check")
            if conn.execute("PRAGMA wal_checkpoint(TRUNCATE)").fetchone()[0]:
                raise ValueError("checkpoint busy")
            size[name] = Path(conn.execute("PRAGMA database_list").fetchone()[2]).stat().st_size
        return size

    def close(self):
        self.h.close()
        self.r.close()
