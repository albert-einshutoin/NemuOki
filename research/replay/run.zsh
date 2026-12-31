#!/bin/zsh
# Run from the repository root via verify-tmp run, with the read-only tools root as $1.
set -eu -o pipefail
: "${VERIFY_LOGS:?use verify-tmp run}" "${TMPDIR:?}" "${1:?pass the tool root}"
T="$1"
export BEND_NO_TELEMETRY=1 DO_NOT_TRACK=1 BUN_CONFIG_NO_INSTALL=1
export RUSTUP_HOME="${RUSTUP_HOME:-$HOME/.rustup}"
export MOON_HOME="$T/moon" PATH="$T/lean/bin:$T/moon/bin:$T/bun/bin:$PATH"
export HOME="$TMPDIR/home" XDG_CACHE_HOME="$TMPDIR/cache" BUN_INSTALL_CACHE_DIR="$TMPDIR/bun-cache" RUSTUP_AUTO_INSTALL=0
mkdir -p "$HOME" "$XDG_CACHE_HOME" "$BUN_INSTALL_CACHE_DIR"
d=research/replay
b="$TMPDIR/out"
mkdir -p "$b"

/bin/zsh "$d/check.zsh"
core="$MOON_HOME/lib/core/_build/wasm/release/bundle"
moonc build-package "$d/step.mbt" -pkg loop -target wasm -i "$core/prelude/prelude.mi:prelude" -i "$core/builtin/builtin.mi:builtin" -o "$b/loop.core"
moonc link-core "$core/builtin/builtin.core" "$core/prelude/prelude.core" "$b/loop.core" -main loop -target wasm -exported_functions step -o "$b/step.wasm"
bun --no-env-file --no-install "$T/bend/bend2/main.ts" "$d/step.bend" -o "$b/step.mjs"
rustc --edition 2021 --crate-type rlib --crate-name rules -O -C codegen-units=1 research/step-v1/rules.rs -o "$b/librules.rlib"
rustc --edition 2021 --crate-type cdylib -O -C codegen-units=1 --extern rules="$b/librules.rlib" "$d/step.rs" -o "$b/replay.dylib"

/usr/bin/time -l bun --no-env-file --no-install "$d/measure.mjs" "$b" > "$VERIFY_LOGS/replay.json" 2> "$VERIFY_LOGS/measure.log" || { head -35 "$VERIFY_LOGS/measure.log"; exit 1; }
wc -c "$b/step.wasm" "$b/step.mjs" "$b/replay.dylib"
head -2 "$VERIFY_LOGS/measure.log"
python3 -B - "$VERIFY_LOGS/replay.json" <<'PY'
import json, statistics, sys
d = json.load(open(sys.argv[1]))
print('initialization ns', d['initNs'])
for group, counts in d['workloads'].items():
    print(group, counts)
    for method in ['branch', 'table', 'moon', 'bend']:
        samples = [r['ns'] / r['count'] for r in d['samples']
                   if r['name'] == group and r['method'] == method]
        assert len(samples) == 9
        print(method, 'ns/step %.2f [%.2f, %.2f]' %
              (statistics.median(samples), min(samples), max(samples)))
PY
