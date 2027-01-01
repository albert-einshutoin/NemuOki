#!/bin/zsh
# Run via verify-tmp from the repository root. Only Swift and Lean are required.
set -eu -o pipefail
: "${VERIFY_LOGS:?use verify-tmp run}" "${TMPDIR:?}"
export HOME="$TMPDIR/home" XDG_CACHE_HOME="$TMPDIR/cache"
d=research/replay
b="$TMPDIR/out"
mkdir -p "$HOME" "$XDG_CACHE_HOME" "$b"
swiftc -swift-version 6 -j 1 -O -whole-module-optimization -module-cache-path "$b/cache" \
  Sources/NemuOki/*.swift "$d/main.swift" -o "$b/golden"
"$b/golden" < contracts/v1/cases.json > "$b/cases.txt"

# Compare the entire report so removing a theorem or extending trust cannot go unnoticed.
lean -j1 --run "$d/Replay.lean" < "$b/cases.txt" 2>&1 | tee "$VERIFY_LOGS/model.log"
diff -u - "$VERIFY_LOGS/model.log" <<'EXPECTED'
'unresolved_step' does not depend on any axioms
'unresolved_history' does not depend on any axioms
'duplicate_keeps_state' does not depend on any axioms
'one_charge_per_request' depends on axioms: [propext, Classical.choice]
'reject_retry' does not depend on any axioms
'reject_loss' does not depend on any axioms
'replay_from_checkpoint' depends on axioms: [propext]
'history_budget' depends on axioms: [propext, Classical.choice, Quot.sound]
'terminal_absorbs' depends on axioms: [propext, Classical.choice, Quot.sound]
'restore_result' depends on axioms: [propext, Classical.choice, Quot.sound]
matched 8255 traces, 10175 steps
EXPECTED
