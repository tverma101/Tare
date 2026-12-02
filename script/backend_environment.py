#!/usr/bin/env python3

"""Create and update Tare's small on-demand Python backend.

The app ships only this installer and the transcription adapters. Python
packages are installed into a user-owned virtual environment the first time a
local model needs them; model weights remain in the normal Hugging Face cache.
"""

import argparse
import json
import os
from pathlib import Path
import subprocess
import sys

MINIMUM_PYTHON = (3, 10)
DEFAULT_VENV = Path.home() / "Library" / "Application Support" / "Tare" / ".venv"
STATE_FILE = "backend-state.json"

CORE_PACKAGES = (
    "huggingface-hub==2.5.0",
    "mlx==0.32.1",
)
PROFILE_PACKAGES = {
    "core": (),
    "whisper": (
        "numba==0.68.1",
        "scipy==1.15.3; python_version == '3.10'",
        "scipy==1.17.0; python_version == '3.11'",
        "scipy==1.18.1; python_version >= '3.12'",
        "tqdm==4.70.1",
        "more-itertools==11.0.0; python_version == '3.10'",
        "more-itertools==11.2.1; python_version >= '3.11'",
        "tiktoken==0.14.0",
    ),
    "parakeet": ("parakeet-mlx==0.8.0",),
    "mlx-audio": (
        "mlx-audio[stt] @ git+https://github.com/Blaizzy/mlx-audio.git@4da826f2d7771fe35df0ececc5694272d7dceaa1",
    ),
    "voxtral": ("mlx-voxtral==0.0.6",),
    "canary": (
        "mlx-lm==0.31.3",
        "transformers==5.25.0",
        "librosa==1.0.1",
    ),
    "moss": (
        "torch==2.15.0",
        "transformers==5.25.0",
        "librosa==1.0.1",
        "moss-transcribe-diarize @ git+https://github.com/OpenMOSS/MOSS-Transcribe-Diarize.git@0e3d1403fd8f1f1c674e883ecee96b9f630794ebe",
    ),
}
# mlx-whisper declares torch because it ships conversion helpers, but its MLX
# transcription path never imports them. Install that one pinned package without
# dependency expansion, provide its actual transcription dependencies above, and
# remove the unused metadata requirement below so `pip check` stays meaningful.
PROFILE_NO_DEP_PACKAGES = {
    "whisper": ("mlx-whisper==0.4.3",),
}

PROFILE_IMPORTS = {
    "core": ("huggingface_hub", "mlx"),
    "whisper": ("mlx_whisper",),
    "parakeet": ("parakeet_mlx",),
    "mlx-audio": ("mlx_audio",),
    "voxtral": ("mlx_voxtral",),
    "canary": ("mlx_lm", "transformers", "librosa"),
    "moss": ("torch", "transformers", "moss_transcribe_diarize"),
}


def main() -> int:
    parser = argparse.ArgumentParser(description="Install or inspect Tare's local Python backend.")
    parser.add_argument("--action", choices=("status", "install"), required=True)
    parser.add_argument("--profile", choices=tuple(PROFILE_PACKAGES), default="core")
    parser.add_argument("--venv", type=Path, default=DEFAULT_VENV)
    args = parser.parse_args()

    if sys.version_info < MINIMUM_PYTHON:
        print(
            "Tare's local backend requires Python 3.10 or newer. Install a current "
            "Python runtime; when launched through Tare this is downloaded automatically.",
            file=sys.stderr,
        )
        return 2

    venv = args.venv.expanduser()
    if args.action == "install":
        try:
            install(venv, args.profile)
        except Exception as exc:
            print(f"backend installation failed: {exc}", file=sys.stderr)
            return 3

    print(json.dumps(status(venv), ensure_ascii=False))
    return 0


def install(venv: Path, profile: str) -> None:
    python = venv_python(venv)
    if not python.is_file():
        venv.parent.mkdir(parents=True, exist_ok=True)
        subprocess.run([sys.executable, "-m", "venv", str(venv)], check=True)

    state = read_state(venv)
    profiles = set(state.get("profiles", []))
    required_profiles = {"core", profile}
    missing_profiles = required_profiles - profiles
    if missing_profiles:
        run_pip(python, ["install", "--upgrade", "pip"])
        all_profiles = profiles | required_profiles
        packages = list(CORE_PACKAGES)
        for installed_profile in sorted(all_profiles):
            packages.extend(PROFILE_PACKAGES[installed_profile])
        no_dep_packages = [
            package
            for installed_profile in sorted(all_profiles)
            for package in PROFILE_NO_DEP_PACKAGES.get(installed_profile, ())
        ]
        if no_dep_packages:
            run_pip(python, ["install", "--upgrade", "--no-deps", *dict.fromkeys(no_dep_packages)])
        if "whisper" in all_profiles:
            remove_unused_torch_requirement(venv)
        if packages:
            run_pip(python, ["install", "--upgrade", *dict.fromkeys(packages)])
        for required_profile in sorted(required_profiles):
            verify_imports(python, required_profile)
        subprocess.run([str(python), "-m", "pip", "check"], check=True, stdout=sys.stderr)
        profiles.update(required_profiles)

    state = {
        "version": 1,
        "profiles": sorted(profiles),
        "pythonVersion": sys.version.split()[0],
    }
    venv.parent.mkdir(parents=True, exist_ok=True)
    (venv.parent / STATE_FILE).write_text(json.dumps(state, indent=2), encoding="utf-8")


def run_pip(python: Path, arguments: list[str]) -> None:
    command = [
        str(python),
        "-m",
        "pip",
        "--disable-pip-version-check",
        *arguments,
    ]
    env = os.environ.copy()
    env["PIP_NO_INPUT"] = "1"
    env["PIP_NO_CACHE_DIR"] = "1"
    env["PYTHONDONTWRITEBYTECODE"] = "1"
    subprocess.run(command, check=True, env=env, stdout=sys.stderr)


def remove_unused_torch_requirement(venv: Path) -> None:
    for metadata in venv.glob("lib/python*/site-packages/mlx_whisper-0.4.3.dist-info/METADATA"):
        lines = metadata.read_text(encoding="utf-8").splitlines()
        metadata.write_text(
            "\n".join(line for line in lines if line != "Requires-Dist: torch") + "\n",
            encoding="utf-8",
        )


def verify_imports(python: Path, profile: str) -> None:
    names = ",".join(PROFILE_IMPORTS[profile])
    script = (
        "import importlib.util, sys; "
        f"missing=[name for name in '{names}'.split(',') if importlib.util.find_spec(name) is None]; "
        "print('missing backend modules: ' + ', '.join(missing), file=sys.stderr) if missing else None; "
        "raise SystemExit(1 if missing else 0)"
    )
    subprocess.run([str(python), "-c", script], check=True)


def status(venv: Path) -> dict:
    python = venv_python(venv)
    state = read_state(venv)
    return {
        "isInstalled": python.is_file(),
        "pythonPath": str(python) if python.is_file() else None,
        "profiles": state.get("profiles", []),
        "sizeBytes": directory_size(venv) if venv.exists() else 0,
        "venvPath": str(venv),
    }


def read_state(venv: Path) -> dict:
    try:
        return json.loads((venv.parent / STATE_FILE).read_text(encoding="utf-8"))
    except (OSError, ValueError):
        return {}


def venv_python(venv: Path) -> Path:
    return venv / "bin" / "python"


def directory_size(root: Path) -> int:
    total = 0
    for path in root.rglob("*"):
        try:
            if path.is_file() and not path.is_symlink():
                total += path.stat().st_size
        except OSError:
            pass
    return total


if __name__ == "__main__":
    raise SystemExit(main())
