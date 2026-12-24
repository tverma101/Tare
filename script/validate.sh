#!/bin/bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"

MODE="${1:-all}"
case "$MODE" in
  all|--helpers-only) ;;
  *) echo "usage: $0 [--helpers-only]" >&2; exit 2 ;;
esac

for shell_script in script/*.sh; do
  bash -n "$shell_script"
done
python3 -m py_compile script/*.py
PYTHONPATH=script python3 -m unittest discover -s script -p "test_*.py"
[[ "$MODE" == --helpers-only ]] && exit 0
swift build
swift run TranscriberCoreSmokeTests
