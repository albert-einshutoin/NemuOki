#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

case "${1:-}" in
  ci-plan)
    echo "All changes: generated types, CLI tool tests, Swift release tests and CLI, v1 conformance, recovery, package smoke"
    exit 0 ;;
  ci|ci-pr|package) ;;
  *) echo "Usage: bash scripts/ci.sh {ci|ci-pr|ci-plan|package}" >&2; exit 2 ;;
esac
[[ $# -eq 1 ]] || exit 2
# One product, one test target. PRs and unknown paths run every check without a diff.
work=.build
if [[ -n "${VERIFY_TMP:-}" ]]; then
  work="$VERIFY_TMP/target/swift"
  export PYENV_ROOT="${PYENV_ROOT:-$HOME/.pyenv}" HOME="$TMPDIR/home" XDG_CACHE_HOME="$TMPDIR/cache"
  mkdir -p "$HOME" "$XDG_CACHE_HOME"
fi
args=(-c release --build-system native --disable-automatic-resolution --jobs 1 --scratch-path "$work")
python3 -B script/products/contracts.py
python3 -B -m unittest discover -s Tests -p 'test_*.py'
swift test "${args[@]}"
swift build "${args[@]}" --product nemuoki
cli="$(swift build "${args[@]}" --show-bin-path)/nemuoki"
python3 -B verify.py "$cli"
python3 -B script/products/recovery.py "$cli"
if [[ "$1" == package ]]; then
  python3 -B script/products/package_cli.py "$cli" --output "$work/dist"
else
  python3 -B script/products/package_cli.py "$cli"
fi
