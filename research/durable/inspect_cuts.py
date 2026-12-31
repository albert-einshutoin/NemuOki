"""Read each interrupted file before repair, then inject a second charge on that file."""
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile

from host import Host, session

days, cli, audit, legacy = sys.argv[1:]
for engine in ("swift", "xstate"):
    for cut in ("transaction", "committed", "received", "startup"):
        with tempfile.TemporaryDirectory(dir=os.environ["TMPDIR"]) as directory:
            run = subprocess.run([sys.executable, "-B", "research/durable/trial.py", "cut", engine,
                                  "transport", cut, directory, days, cli, legacy], timeout=30)
            if run.returncode != 73:
                raise ValueError("no interruption")
            host = Host(Path(directory), engine, cli, legacy, False)
            n = host.check()
            queue = host.h.execute("SELECT count(*) FROM queue WHERE ack=0").fetchone()[0]
            ledger = host.h.execute("SELECT count(*) FROM seen WHERE key='w14'").fetchone()[0]
            delivered = host.r.execute("SELECT count(*) FROM receipts WHERE day=14").fetchone()[0]
            expected = 0 if cut == "transaction" else n
            if (queue, ledger, delivered) != (expected, expected, n if cut == "received" else 0):
                raise ValueError("unexpected database contents")
            with session(host.command) as worker:
                if not ledger:
                    host.step(worker, 14, "wake", "w14", "w14")
                host.drain()
                host.step(worker, 14, "wake", "alias", "w14")
            # The same stored requests, responses, states and queue go to both auditors.
            before = host.check()
            host.audit = audit
            after = host.check("2 stale")
            host.close()
            print(json.dumps(dict(engine=engine, cut=cut, queue=queue, ledger=ledger,
                                  receiver=delivered, missedBefore=before, rejectedAfter=after)))
