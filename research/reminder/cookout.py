"""Only extract reviewed pure functions. No runner, storage, credentials or package install."""
from hashlib import sha256
import json
import subprocess

REV = "489f2febaf3f68b7a5fc38ccff5100c1286306d7"


def excerpt(path, digest, *ranges):
    raw = subprocess.check_output([
        "curl", "-qfsS", "--max-time", "15", "--max-filesize", "65000",
        f"https://raw.githubusercontent.com/mattpocock/cookout/{REV}/app/modules/{path}"
    ], timeout=20)
    if sha256(raw).hexdigest() != digest:
        raise ValueError(path)
    lines = raw.decode().splitlines()
    return "\n".join(s for a, b in ranges for s in lines[a - 1:b])


def compare(rows):
    dates = excerpt("storage/lib/server/nudges.ts",
                    "61e5e3ce26c5b56001ca58690d534aab20ac30a6f6c3be74eb0b366813b305e7",
                    (97, 119))
    queue = excerpt("cli/lib/server/wake-waiting.ts",
                    "cdd3931d46835e3f6da06b3f0c0185721dd626a8fff3a4a4571da83f46db8556",
                    (9, 11), (40, 47), (51, 78), (94, 104), (113, 121), (131, 137), (160, 177))
    # Supply the array, predicate and UTC date primitives used in this projection.
    code = dates + "\n" + queue + "\nconst rows = " + json.dumps(rows) + ";\n" + """
const Arr = {
  map: (xs, f) => xs.map(f), filter: (xs, f) => xs.filter(f),
  dedupeWith: (xs, eq) => xs.filter((x, i) => xs.findIndex(y => eq(x, y)) === i)
};
const Predicate = {isUndefined: x => x === undefined};
const later = (at, days) => new Date(Date.parse(at)+days*86400000).toISOString().replace(".000Z","Z");
const nudges = rows.map(r => {
  if (r.phase === "done") return false; // closed threads are excluded by listOpenThreads
  const latest = new Map();
  if (r.last) latest.set(1, {kind:r.attempts === 1 ? "first":"second", raisedAt:r.last});
  const schedule = dueOf({intervals:{first:3,second:7}, latest, since:"2026-01-01T00:00:00Z", snoozes:new Map()});
  const [next] = schedule({message:{id:1}, lastActivityAt:r.message ?? r.activity});
  return !!next && next.at <= r.now;
});
const repeated = Array(32).fill({message:{id:1}});
const [heard, queued] = withHeard(repeated)(nothingWaiting);
function drain(state) {
  let runs = 0;
  while (state.queued.length && runs < 32) {
    const [items, taken] = takeQueued(state);
    state = doneRunning(withRetried(items)(withRun(items)(taken)));
    runs++;
  }
  return {state, runs};
}
const initial = drain(queued);
const [, reset] = withRedelivered(repeated)(initial.state);
console.log(JSON.stringify({nudges, distinct:heard.fresh.length, runs:initial.runs,
    afterReset:drain(reset).runs, afterFreshQueue:drain(queued).runs}));
"""
    raw = subprocess.check_output(
        ["node", "--permission", "--no-addons", "--input-type=module-typescript"],
        input=code.encode(), timeout=15)
    return json.loads(raw)
