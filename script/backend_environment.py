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
import tempfile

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
    is_new = not python.is_file()
    if is_new:
        venv.parent.mkdir(parents=True, exist_ok=True)
        subprocess.run([sys.executable, "-m", "venv", str(venv)], check=True)

    profiles = set() if is_new else installed_profiles(venv)
    required_profiles = {"core", profile}
    all_profiles = profiles | required_profiles
    repair = False
    if profiles:
        try:
            verify_profiles(python, profiles | {"core"})
        except (OSError, subprocess.CalledProcessError):
            repair = True
    if repair or not required_profiles <= profiles:
        try:
            subprocess.run([str(python), "-m", "pip", "--version"], check=True, stdout=sys.stderr)
        except subprocess.CalledProcessError:
            subprocess.run([str(python), "-m", "ensurepip", "--upgrade"], check=True, stdout=sys.stderr)
        run_pip(python, ["install", "--upgrade", "pip"])
        packages = list(CORE_PACKAGES)
        for installed_profile in sorted(all_profiles):
            packages.extend(PROFILE_PACKAGES[installed_profile])
        no_dep_packages = [
            package
            for installed_profile in sorted(all_profiles)
            for package in PROFILE_NO_DEP_PACKAGES.get(installed_profile, ())
        ]
        install_args = ["install", "--force-reinstall" if repair else "--upgrade"]
        if no_dep_packages:
            run_pip(python, [*install_args, "--no-deps", *dict.fromkeys(no_dep_packages)])
        if "whisper" in all_profiles:
            remove_unused_torch_requirement(venv)
        run_pip(python, [*install_args, *dict.fromkeys(packages)])
        verify_profiles(python, all_profiles)

    state = {
        "version": 1,
        "profiles": sorted(all_profiles),
        "pythonVersion": sys.version.split()[0],
    }
    state_path = venv.parent / STATE_FILE
    with tempfile.NamedTemporaryFile(mode="w", encoding="utf-8", dir=state_path.parent, delete=False) as temporary:
        temp_path = Path(temporary.name)
        try:
            json.dump(state, temporary, indent=2)
            temporary.close()
            temp_path.replace(state_path)
        finally:
            temp_path.unlink(missing_ok=True)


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


def verify_profiles(python: Path, profiles: set[str]) -> None:
    modules = sorted({module for profile in profiles for module in PROFILE_IMPORTS[profile]})
    subprocess.run(
        [str(python), "-c", "import importlib, sys; [importlib.import_module(name) for name in sys.argv[1:]]", *modules],
        check=True,
        stdout=sys.stderr,
    )
    subprocess.run([str(python), "-m", "pip", "check"], check=True, stdout=sys.stderr)


def installed_profiles(venv: Path) -> set[str]:
    profiles = read_state(venv).get("profiles", [])
    if not isinstance(profiles, list):
        return set()
    return {name for name in profiles if isinstance(name, str) and name in PROFILE_PACKAGES}


def status(venv: Path) -> dict:
    python = venv_python(venv)
    profiles = sorted(installed_profiles(venv)) if python.is_file() else []
    return {
        "isInstalled": bool(profiles and python.is_file()),
        "pythonPath": str(python) if python.is_file() else None,
        "profiles": profiles,
        "sizeBytes": directory_size(venv) if venv.exists() else 0,
        "venvPath": str(venv),
    }


def read_state(venv: Path) -> dict:
    try:
        state = json.loads((venv.parent / STATE_FILE).read_text(encoding="utf-8"))
    except (OSError, ValueError):
        return {}
    return state if isinstance(state, dict) else {}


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
