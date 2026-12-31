"""Real process exits; simulated WAL damage on detached, tiny SQLite images only."""
import json
import os
from pathlib import Path
import sqlite3
import subprocess
import sys
import tempfile

from authority import acquire, advance, authority, compare, read, record_witness, recover_lease, stamp
from cuts import branches, check, encode, load, local, save, session
from race import expect


def crash_writer(path, phase):
    before, after = json.load(sys.stdin)
    if phase == "lease":
        conn = authority(path, before)
        conn.execute("PRAGMA wal_autocheckpoint=0")
        expect(acquire(conn,"a",0), ("a",1))
    else:
        conn = local(path)
        with conn:
            save(conn, before)
    expect(conn.execute("PRAGMA fullfsync").fetchone(), (1,))
    expect(conn.execute("PRAGMA synchronous").fetchone(), (2,))
    expect(conn.execute("PRAGMA wal_checkpoint(TRUNCATE)").fetchone(), (0,0,0))
    if phase == "lease":
        expect(acquire(conn,"b",5), ("b",2))
    else:
        conn.execute("BEGIN IMMEDIATE")
        save(conn, after)
        if phase == "committed":
            conn.commit()
    os._exit(73)


def stop(path, phase, before, after):
    p = subprocess.run([sys.executable, "-B", __file__, "writer", path, phase],
                       input=encode([before,after]).encode(), timeout=20)
    expect(p.returncode, 73)
    wal = Path(str(path)+"-wal")
    return path.read_bytes(), wal.read_bytes() if wal.is_file() else b""


def image(directory, name, data, wal):
    path = directory/(name+".db")
    if path.exists():
        raise ValueError("unexpected existing image")
    path.write_bytes(data)
    if wal:
        Path(str(path)+"-wal").write_bytes(wal)
    return path


def verify_disk(path, trusted, expected, auditor, single):
    conn = sqlite3.connect(path)
    try:
        expect(conn.execute("PRAGMA integrity_check").fetchone(), ("ok",))
        row = load(conn)
        expect(row, expected)
        expect(check(single,[row["cut"]]), ["ok"])
        result = compare(auditor, trusted, row)
        if row == trusted:
            expect(result, "ok")
            return 0
        expect(result.split()[-1], "stale")
        # The witness is explicitly designated as committed, not chosen by length.
        expect(compare(auditor, row, trusted), "ok")
        with conn:
            save(conn, trusted)
    finally:
        conn.close()
    reopened = sqlite3.connect(path)
    try:
        expect(load(reopened), trusted)
        expect(compare(auditor, trusted, load(reopened)), "ok")
    finally:
        reopened.close()
    return 1


def durability(directory, before, after, phase, auditor, single):
    path = directory/"device.db"
    data, wal = stop(path,phase,before,after)
    # A separate known-good commit is an explicit experimental precondition.
    expected = after if phase == "committed" else before
    witness = local(directory/"witness.db")
    with witness:
        save(witness, expected)
    witness.close()
    witness = sqlite3.connect(directory/"witness.db")
    trusted = load(witness)
    witness.close()
    expect(verify_disk(path,trusted,expected,auditor,single), 0)
    if phase != "committed":
        return dict(real="prior", wal=len(wal))
    page = int.from_bytes(wal[8:12],"big")
    frame = 24+page
    if len(wal)<32+2*frame or (len(wal)-32)%frame:
        raise ValueError("expected a multi-frame transaction")
    # No shared-memory index is copied. SQLite must rebuild it from the surviving WAL.
    loss = {"missing":b"", "oneFrame":wal[:32+frame], "tail":wal[:-1],
            "damaged":wal[:-1]+bytes([wal[-1]^1])}
    for name, fragment in loss.items():
        damaged = image(directory,name,data,fragment)
        expect(verify_disk(damaged,trusted,before,auditor,single), 1)
    return dict(real="committed", wal=len(wal), detected=list(loss), repaired=len(loss))

def rollover(directory, rows, auditor):
    path = directory/"receiver.db"
    data, wal = stop(path,"lease",rows["base"],None)
    if not wal:
        raise ValueError("missing lease WAL")
    good = authority(path)
    expect(stamp(good), ["b",2,10,5,0])
    backup = local(directory/"witness.db")
    # Independent witness of the grant, kept while the damaged receiver is tested.
    expect(recover_lease(good,backup,auditor), "offline")
    record_witness(good,backup)
    expect(recover_lease(good,backup,auditor), "ok")
    expect(recover_lease(good,None,auditor), "offline")
    expect(acquire(good,"b",10), ("b",3))
    expect(advance(good,("b",2),10,0,auditor,rows["b"]), "lease")
    stale = authority(image(directory,"stale",data,b""))
    expect(stamp(stale), ["a",1,5,0,0])
    expect(compare(auditor,load(backup),read(stale)[1]), "ok")
    expect(recover_lease(stale,backup,auditor), "stale")
    expect(read(stale)[0], 0)
    stale.close()
    expect(advance(good,("b",3),10,0,auditor,rows["b"]), "ok")
    expect(advance(good,("b",3),10,1,auditor), "ok")
    expect(recover_lease(good,backup,auditor), "stale")
    record_witness(good,backup)
    expect(recover_lease(good,backup,auditor), "ok")
    with good:
        good.execute("DELETE FROM receipts")
    expect(compare(auditor,load(backup),read(good)[1]), "ok")
    expect(recover_lease(good,backup,auditor), "stale")
    good.close()
    backup.close()
    # Unprotected control on another disposable image. Reuses the expired (b,2).
    control = authority(image(directory,"control",data,b""))
    expect(acquire(control,"b",10), ("b",2))
    expect(advance(control,("b",2),10,0,auditor,rows["b"]), "ok")
    expect(advance(control,("b",2),10,1,auditor), "ok")
    expect(control.execute("SELECT count(*) FROM receipts").fetchone()[0], 1)
    control.close()
    return dict(expiredAcceptedWithoutWitness=1, expiredAcceptedWithWitness=0, offlineHeld=1,
                witnessLagHeld=1, receiptLossHeld=1)


if __name__ == "__main__":
    if sys.argv[1] == "writer":
        crash_writer(Path(sys.argv[2]),sys.argv[3])
    cli, single, checker = sys.argv[1:]
    with session([checker]) as auditor:
        for engine in ("swift","xstate"):
            rows = branches(engine,cli)
            for before, after in [("base","a"), ("a","aAck"), ("aCancel","aLate")]:
                for phase in ("inflight","committed"):
                    with tempfile.TemporaryDirectory(dir=os.environ["TMPDIR"]) as d:
                        result = durability(Path(d),rows[before],rows[after],phase,auditor,single)
                        print(encode(dict(engine=engine, change=after, **result)),flush=True)
            with tempfile.TemporaryDirectory(dir=os.environ["TMPDIR"]) as d:
                print(encode(dict(engine=engine, **rollover(Path(d), rows, auditor))),flush=True)
