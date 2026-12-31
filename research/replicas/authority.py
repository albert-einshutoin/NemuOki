"""Test only. A single local receiver owns ordering for one synthetic scope and work."""
import json

from cuts import acknowledge, db, encode, exchange, load, save


def compare(auditor, trusted, proposed):
    request = dict(committed=trusted["cut"], candidate=proposed["cut"])
    return exchange(auditor, (encode(request)+"\n").encode()).decode()


def authority(path, base=None):
    conn = db(path)
    conn.execute("PRAGMA fullfsync=ON")
    if base is not None:
        conn.executescript("""
            CREATE TABLE head(owner TEXT, generation INTEGER, expires INTEGER, clock INTEGER,
                              revision INTEGER, checkpoint TEXT);
            CREATE TABLE receipts(occurrence TEXT PRIMARY KEY, delivery TEXT UNIQUE);
        """)
        with conn:
            conn.execute("INSERT INTO head VALUES('',0,0,0,0,?)", (encode(base),))
    return conn


def read(conn):
    rev, state = conn.execute("SELECT revision,checkpoint FROM head").fetchone()
    return rev, json.loads(state)


def stamp(conn):
    return list(conn.execute("SELECT owner,generation,expires,clock,revision FROM head").fetchone())


def evidence(conn):
    receipts = conn.execute("SELECT * FROM receipts ORDER BY occurrence").fetchall()
    return encode([stamp(conn), receipts])


def record_witness(conn, witness):
    # A test fixture for a separately retained, trusted commit. This does not make
    # two SQLite transactions atomic. A missed witness update must stop recovery.
    with conn, witness:
        conn.execute("BEGIN IMMEDIATE")
        save(witness, read(conn)[1])
        witness.execute("CREATE TABLE IF NOT EXISTS authority_cut(id INTEGER PRIMARY KEY, evidence TEXT)")
        witness.execute("INSERT OR REPLACE INTO authority_cut VALUES(1,?)", (evidence(conn),))


def recover_lease(conn, witness, auditor):
    # Called during exclusive receiver startup, before enabling a writer.
    if witness is None:
        return "offline"
    with conn, witness:
        conn.execute("BEGIN IMMEDIATE")
        witness.execute("BEGIN")
        if not witness.execute("SELECT 1 FROM sqlite_master WHERE name='authority_cut'").fetchone():
            return "offline"
        saved = witness.execute("SELECT evidence FROM authority_cut WHERE id=1").fetchone()
        if not saved:
            return "offline"
        if saved[0] != evidence(conn):
            return "stale"
        row = read(conn)[1]
        base = load(witness)
        if compare(auditor,base,row)!="ok" or compare(auditor,row,base)!="ok":
            return "stale"
        return "ok"


def tick(conn, now):
    # Include failed attempts, so an expired owner cannot revive on clock rollback.
    return conn.execute("UPDATE head SET clock=? WHERE clock<=?", (now, now)).rowcount == 1


def acquire(conn, owner, now):
    # now is the receiver's clock, never a cached client timestamp.
    with conn:
        conn.execute("BEGIN IMMEDIATE")
        if not tick(conn, now):
            return None
        changed = conn.execute("""UPDATE head SET owner=?,generation=generation+1,expires=?
                                  WHERE expires<=?""", (owner, now+5, now))
        if changed.rowcount != 1:
            return None
        return owner, conn.execute("SELECT generation FROM head").fetchone()[0]


def advance(conn, lease, now, revision, auditor, proposal=None):
    """Check the fence again at the mock effect. Receipt and ack share this transaction."""
    with conn:
        conn.execute("BEGIN IMMEDIATE")
        if not tick(conn, now) or not conn.execute(
            "SELECT 1 FROM head WHERE owner=? AND generation=? AND expires>?", (*lease, now)
        ).fetchone():
            return "lease"
        current, prior = read(conn)
        if revision != current:
            return "version"
        old = prior["cut"]
        if proposal is not None:
            new = proposal
            cut = new["cut"]
            if old["pending"] or len(cut["steps"]) != len(old["steps"])+1 or cut["delivered"] != old["delivered"]:
                return "conflict"
        else:
            if len(old["pending"]) != 1:
                return "no pending"
            new = acknowledge(prior)
        if compare(auditor, prior, new) != "ok":
            return "conflict"
        if proposal is None:
            # Single mock read receiver. An external service would need its own durable guard.
            step = old["steps"][-1]
            delivery = json.loads(step["response"])["output"]["requestId"]
            if delivery != old["pending"][0]:
                return "conflict"
            conn.execute("INSERT INTO receipts VALUES(?,?)", (step["occurrence"], delivery))
        conn.execute("UPDATE head SET revision=revision+1,checkpoint=?", (encode(new),))
        return "ok"
