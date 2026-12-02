#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
PROFILE="${1:-core}"
TARGET_VENV="${TARE_BACKEND_VENV:-$ROOT_DIR/.venv}"

case "$PROFILE" in
  core|whisper|parakeet|mlx-audio|voxtral|canary|moss)
    ;;
  --help|-h)
    cat <<'USAGE'
usage: ./script/setup_transcription_backend.sh [core|whisper|parakeet|mlx-audio|voxtral|canary|moss]

Installs only the backend needed for development. The release app does not
bundle this environment; the app installs the same profiles on demand under
~/Library/Application Support/Tare/.venv.

Set TARE_BACKEND_VENV to choose a different virtual-environment path.
USAGE
    exit 0
    ;;
  *)
    echo "unknown backend profile: $PROFILE" >&2
    echo "usage: $0 [core|whisper|parakeet|mlx-audio|voxtral|canary|moss]" >&2
    exit 2
    ;;
esac

PYTHON_BIN=""
for candidate in \
  "$(command -v python3 2>/dev/null || true)" \
  /opt/homebrew/bin/python3.13 \
  /opt/homebrew/bin/python3.12 \
  /opt/homebrew/bin/python3.11 \
  /usr/local/bin/python3.13 \
  /usr/local/bin/python3.12 \
  /usr/local/bin/python3.11 \
  /usr/bin/python3
do
  if [[ -x "$candidate" ]]; then
    version="$($candidate -c 'import sys; print(f"{sys.version_info.major}{sys.version_info.minor}")' 2>/dev/null || echo 0)"
    if [[ "$version" -ge 310 ]]; then
      PYTHON_BIN="$candidate"
      break
    fi
  fi
done

if [[ -z "$PYTHON_BIN" ]]; then
  echo "Python 3.10 or newer is required. Install it with: brew install python@3.12" >&2
  exit 1
fi

"$PYTHON_BIN" "$ROOT_DIR/script/backend_environment.py" \
  --action install \
  --profile "$PROFILE" \
  --venv "$TARGET_VENV"
