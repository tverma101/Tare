#!/bin/bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"

bash -n script/*.sh
python3 -m py_compile script/*.py
swift build
swift run TranscriberCoreSmokeTests
