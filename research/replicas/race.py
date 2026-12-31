"""Two independent offline files and a third, shared local read receiver."""
from concurrent.futures import ThreadPoolExecutor
import json
import os
from pathlib import Path
import sys
import tempfile
from threading import Barrier
from time import monotonic_ns

from authority import acquire, advance, authority, compare, read, record_witness, recover_lease
from cuts import branches, check, encode, load, local, save, session


def expect(actual, expected):
    if actual != expected:
        raise ValueError((actual, expected))


def attempt(path, name, barrier):
    conn = authority(path)
    try:
        barrier.wait(timeout=5)
        return acquire(conn, name, 0)
    finally:
        conn.close()


def trial(tmp, rows, auditor, single, cut, order):
    # Each device saves a plan without network access. Neither plan confers authority.
    copies = {}
    for owner in order:
        path = tmp / (owner+".db")
        conn = local(path)
        with conn:
            save(conn, rows[owner])
        conn.close()
        conn = local(path)
        copies[owner] = load(conn)
        conn.close()
        expect(copies[owner], rows[owner])
    expect(check(single, [p["cut"] for p in copies.values()]), ["ok","ok"])
    # E11's delivery-ID-only policy, applied independently. No cross-device arbiter.
    path = tmp/"receiver.db"
    receiver = authority(path, rows["base"])
    with receiver:
        for proposal in copies.values():
            key, = proposal["cut"]["pending"]
            receiver.execute("INSERT INTO receipts VALUES(?,?)", (key,key))
    baseline = receiver.execute("SELECT count(*) FROM receipts").fetchone()[0]
    expect(baseline, 2)
    with receiver:
        receiver.execute("DELETE FROM receipts")

    barrier = Barrier(2)
    with ThreadPoolExecutor(max_workers=2) as pool:
        futures = [pool.submit(attempt,path,name,barrier) for name in order]
        winner, = [token for future in futures if (token := future.result()) is not None]
    old = winner[0]
    other = "b" if old == "a" else "a"
    expect(read(receiver)[0], 0)
    if cut != "before":
        expect(advance(receiver,winner,1,0,auditor,copies[old]), "ok")
    if cut == "ackLost":
        expect(advance(receiver,winner,2,1,auditor), "ok")

    # The first client loses connectivity. Reopen the receiver and use its clock.
    witness = local(tmp/"witness.db")
    record_witness(receiver, witness)
    witness.close()
    receiver.close()
    receiver = authority(path)
    witness = local(tmp/"witness.db")
    expect(recover_lease(receiver,None,auditor), "offline")
    expect(recover_lease(receiver,witness,auditor), "ok")
    witness.close()
    rev = read(receiver)[0]
    expect(acquire(receiver,other,4), None)
    expect(advance(receiver,winner,5,rev,auditor,copies[old]), "lease")
    expect(advance(receiver,winner,4,rev,auditor,copies[old]), "lease")
    current = acquire(receiver,other,5)
    expect(current, (other,2))
    start = monotonic_ns()
    expect(advance(receiver,winner,6,rev,auditor), "lease")
    expect(advance(receiver,(other,1),6,rev,auditor), "lease")
    expect(advance(receiver,(old,2),6,rev,auditor), "lease")
    chosen = other if cut == "before" else old
    if cut == "before":
        expect(advance(receiver,current,6,0,auditor,copies[chosen]), "ok")
    if cut != "ackLost":
        expect(advance(receiver,current,6,1,auditor), "ok")
    expect(advance(receiver,current,6,2,auditor), "no pending")
    rev, canonical = read(receiver)
    expect(rev, 2)
    expect(canonical, rows[chosen+"Ack"])
    expect(receiver.execute("SELECT * FROM receipts").fetchall(), [("alarm", chosen+"/reconcile")])
    resolved = monotonic_ns()-start
    # Both pending views are stale: one fork and one lost acknowledgement.
    expect(advance(receiver,current,6,0,auditor,copies[old]), "version")
    for owner, branch in copies.items():
        expect(compare(auditor, canonical, branch), "2 stale" if owner==chosen else "1 stale")
        conn = local(tmp/(owner+".db"))
        with conn:
            conn.execute("CREATE TABLE quarantine(plan TEXT)")
            conn.execute("INSERT INTO quarantine VALUES(?)", (encode(branch),))
            save(conn, canonical)
        expect(load(conn), canonical)
        conn.close()
    # Even a current token may not splice a foreign prefix into the next round.
    loser = "b" if chosen=="a" else "a"
    expect(advance(receiver,current,6,2,auditor,rows[loser+"Next"]), "conflict")
    expect(compare(auditor, canonical, rows[chosen+"Alias"]), "ok")
    expect(compare(auditor, rows[chosen+"Cancel"], rows[chosen+"Late"]), "ok")
    expect(advance(receiver,current,7,2,auditor,rows[chosen+"Next"]), "ok")
    expect(advance(receiver,current,7,3,auditor), "ok")
    expect(receiver.execute("SELECT count(*) FROM receipts").fetchone()[0], 2)
    expect(json.loads(read(receiver)[1]["cut"]["snapshot"])["remainingSteps"], 1)
    expect(receiver.execute("PRAGMA integrity_check").fetchone(), ("ok",))
    receiver.close()
    return dict(cut=cut, first=old, localOnly=baseline, fenced=1, restored=2, startupVerified=1,
                rejectedLease=5, rejectedVersion=1, next=1, resolutionNs=resolved)


if __name__ == "__main__":
    cli, single, checker = sys.argv[1:]
    with session([checker]) as auditor:
        for i in range(6):
            for engine in (["swift","xstate"] if i%2==0 else ["xstate","swift"]):
                rows = branches(engine,cli)
                for cut in ("before","queued","ackLost"):
                    with tempfile.TemporaryDirectory(dir=os.environ["TMPDIR"]) as d:
                        result = trial(Path(d),rows,auditor,single,cut,"ab" if i%2==0 else "ba")
                        print(json.dumps(dict(engine=engine,**result)),flush=True)
