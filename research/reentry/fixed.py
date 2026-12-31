"""Run isolated fixed-version functions. Public downloads never include a local input."""
from hashlib import sha256
import json
from pathlib import Path
import subprocess

from compare import root, rows, tmp

TAKT = "nrslib/takt/1157cb9112e3956f3ab793b12a7712fb8cc0a02b"
NOODLE = "poteto/noodle/82d2921c52370f23f29086de81ccfb600939c037"
HASHES = {
    "loop/reconcile.go": "0d72d8e991fb674d0f7921835f4882b11e7a73a0e460294e8cdb6b71f06250bf",
    "loop/orders.go": "cc222862fb2ea1ec8e639d5b9ded5c4fd94ad7733e38f0b95e683f53e781aef5",
    "internal/dispatch/dispatch.go": "38add7fb9dfe23cd998ca3a2185c44ff4adf57fe12af6ec2d02e39c4234d4c62",
    "internal/dispatch/types.go": "6b755f66dbb6e262415d357de8ea0f9767a36e4d883dfb2369db1f1463a3062e",
    "internal/state/state.go": "8ca6aac3c2193d960b78c45c2e52dab8ad490c7ab34a37d3d630e898e8ffe9cd",
    "internal/procx/procx.go": "91fc887b0b43c9be0f323bc21dfd6af102a2baf95abfb7c1d9331e4a97723e02",
    "internal/procx/is_pid_alive_unix.go": "51367350a685db7fe8b932428ead6a6f42db246504a91e2b13a13117e4dd7005",
    "runtime/process_recover.go": "235e46cd54b343d6de2a2501d7c2abc9c98d6515ebb287c2af39d3bad8c320e8",
    "src/core/workflow/engine/cycle-detector.ts": "baaff01406fbae3685296b3d9f5c184a7e60e8ea0ef3f0233213fb2b5e9c8097",
    "src/core/workflow/engine/loop-detector.ts": "b290fbf96fa750291b7e1178b7173c5861d46a7b2904a2fbc46f2083f86d8891",
}
RANGES = {
    "loop/reconcile.go": [[98, 149], [198, 264], [325, 330]],
    "loop/orders.go": [[33, 37], [195, 237]],
    "internal/dispatch/dispatch.go": [[16, 25], [38, 129], [264, 308]],
    "internal/dispatch/types.go": [[9, 29]],
    "internal/state/state.go": [[14, 49], [161, 187], [304, 316]],
    "internal/procx/procx.go": [[12, 27]],
    "internal/procx/is_pid_alive_unix.go": [[12, 21]],
    "runtime/process_recover.go": [[27, 80], [83, 89], [105, 130]],
}


def source(path):
    project = NOODLE if path in RANGES else TAKT
    url = f"https://raw.githubusercontent.com/{project}/{path}"
    raw = subprocess.check_output(["curl", "-q", "-fsS", "--max-time", "25",
                                   "--max-filesize", "180000", url], timeout=30)
    if sha256(raw).hexdigest() != HASHES[path]:
        raise ValueError(f"source mismatch: {path}")
    return raw.decode()


def takt():
    cases = [r for r in rows if r["case"] == "ordinary"]
    code = "\n".join(source(path) for path in HASHES if path not in RANGES)
    code += "\nconst inputs = " + json.dumps(cases) + ";\n"
    code += """
    const results = inputs.map(r => {
      const detector = new CycleDetector([{cycle:[...r.cycle], threshold:r.threshold,
                                            ignoreSteps:[...r.ignoring]}]);
      const loop = new LoopDetector();
      if (r.name === 'restarted-judgment') {
        detector.recordAndCheck("A","B");
        detector.recordAndCheck("B","A");
        detector.reset();
      }
      let cycle = false, repeat = false;
      for (let i=0; i<r.history.length; i++) {
        const step = r.history[i], next = r.history[i+1] ?? r.next;
        repeat = loop.check(step).isLoop;
        cycle = next !== null && detector.recordAndCheck(step,next).triggered;
      }
      return {name:r.name, cycle, repeat};
    });
    console.log(JSON.stringify(results));
    """
    out = json.loads(subprocess.check_output(["node", "--input-type=module-typescript"],
                                            input=code.encode(), timeout=20))
    for r, item in zip(cases, out, strict=True):
        if item != dict(name=r["name"], cycle=r["verdict"] != "none",
                        repeat=r["name"] == "same-step-exit"):
            raise ValueError(item)
    return out


def noodle():
    code = Path(__file__).with_name("noodle.go.in").read_text()
    for path, ranges in RANGES.items():
        lines = source(path).splitlines()
        for a, b in ranges:
            snippet = "\n".join(lines[a-1:b]).replace("state.", "").replace("procx.", "")
            code += "\n" + snippet.replace("ingest.EventSessionAdopted", '"adopted"') + "\n"
    config = tmp/"importcfg"
    with config.open("wb") as f:
        subprocess.run(["go", "list", "-deps", "-export", "-f",
                        "{{if .Export}}packagefile {{.ImportPath}}={{.Export}}{{end}}",
                        "context", "encoding/json", "errors", "fmt", "os", "path/filepath",
                        "regexp", "slices", "strings", "syscall", "time"], stdout=f, check=True, timeout=120)
    obj, binary = tmp/"noodle.o", tmp/"noodle"
    subprocess.run(["go", "tool", "compile", "-p", "main", "-importcfg", config,
                    "-o", obj, "/dev/stdin"], input=code.encode(), check=True, timeout=30)
    subprocess.run(["go", "tool", "link", "-importcfg", config, "-o", binary, obj],
                   check=True, timeout=30)
    out = []
    for case in (r["case"] for r in rows if r["case"] != "ordinary"):
        item = json.loads(subprocess.check_output([binary, case], timeout=10))
        adopted = {"live":"s1", "otherDelivery":"s1", "ambiguous":"s2"}.get(case, "")
        plan = int(not adopted and case != "cancelled")
        if (item["name"] != case or item["adopted"] != adopted or item["plan"] != plan
                or item["orders"] != plan or item["degraded"] != (case == "recoverError")
                or item["stage"] != ("pending" if plan else "running")
                or item["attempt"] != ("cancelled" if plan else "running")):
            raise ValueError(item)
        out.append(item)
    return out


if __name__ == "__main__":
    for run in (takt, noodle):
        result = run()
        (root/f"{run.__name__}.json").write_text(json.dumps(result))
        print(run.__name__, len(result), "matched", flush=True)
