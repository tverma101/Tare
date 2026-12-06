import json
import os
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path
from unittest import mock

import backend_environment
import manage_models


class BackendEnvironmentInstallTests(unittest.TestCase):
    def make_layout(self):
        temporary = tempfile.TemporaryDirectory()
        root = Path(temporary.name)
        venv = root / "backend-venv"
        return temporary, root, venv

    def write_state(self, venv, profiles):
        (venv.parent / backend_environment.STATE_FILE).write_text(
            json.dumps({"version": 1, "profiles": profiles, "pythonVersion": "3.12.0"}),
            encoding="utf-8",
        )

    def create_python(self, venv):
        python = backend_environment.venv_python(venv)
        python.parent.mkdir(parents=True, exist_ok=True)
        python.write_text("#!/bin/sh\n", encoding="utf-8")
        return python

    def test_stale_state_is_ignored_when_venv_was_removed(self):
        temporary, _root, venv = self.make_layout()
        with temporary:
            self.write_state(venv, ["core", "whisper"])
            run_calls = []

            def run_side_effect(command, **kwargs):
                run_calls.append(command)
                if command[:3] == [sys.executable, "-m", "venv"]:
                    self.create_python(venv)
                return subprocess.CompletedProcess(command, 0)

            with mock.patch.object(backend_environment.subprocess, "run", side_effect=run_side_effect), \
                 mock.patch.object(backend_environment, "run_pip") as run_pip, \
                 mock.patch.object(backend_environment, "verify_profiles") as verify_profiles:
                backend_environment.install(venv, "parakeet")

            self.assertIn([sys.executable, "-m", "venv", str(venv)], run_calls)
            pip_arguments = [call.args[1] for call in run_pip.call_args_list]
            flattened = [item for arguments in pip_arguments for item in arguments]
            self.assertIn("parakeet-mlx==0.8.0", flattened)
            self.assertIn("huggingface-hub==2.5.0", flattened)
            verify_profiles.assert_called_once()
            state = json.loads((venv.parent / backend_environment.STATE_FILE).read_text(encoding="utf-8"))
            self.assertEqual(state["profiles"], ["core", "parakeet"])
            self.assertNotIn("whisper", state["profiles"])

    def test_broken_reported_stack_force_reinstalls_without_deleting_venv(self):
        temporary, _root, venv = self.make_layout()
        with temporary:
            python = self.create_python(venv)
            marker = venv / "preserve-me"
            marker.write_text("keep", encoding="utf-8")
            self.write_state(venv, ["core", "whisper"])

            with mock.patch.object(backend_environment.subprocess, "run", return_value=subprocess.CompletedProcess([], 0)) as subprocess_run, \
                 mock.patch.object(backend_environment, "run_pip") as run_pip, \
                 mock.patch.object(
                     backend_environment,
                     "verify_profiles",
                     side_effect=[subprocess.CalledProcessError(1, ["verify"]), None],
                 ) as verify_profiles:
                backend_environment.install(venv, "parakeet")

            self.assertTrue(python.is_file())
            self.assertTrue(marker.is_file())
            self.assertEqual(verify_profiles.call_count, 2)
            pip_arguments = [call.args[1] for call in run_pip.call_args_list]
            no_dep = next((args for args in pip_arguments if "--no-deps" in args), None)
            ordinary = next((args for args in pip_arguments if "mlx-whisper==0.4.3" not in args and "numba==0.68.1" in args), None)
            self.assertIsNotNone(no_dep)
            self.assertIsNotNone(ordinary)
            self.assertIn("--force-reinstall", no_dep)
            self.assertIn("--force-reinstall", ordinary)
            self.assertIn("mlx-whisper==0.4.3", no_dep)
            self.assertIn("parakeet-mlx==0.8.0", ordinary)
            self.assertTrue(all(args != [sys.executable, "-m", "venv", str(venv)] for args in [c.args[0] for c in subprocess_run.call_args_list]))

    def test_unchanged_valid_profiles_verify_without_provisioning_network_work(self):
        temporary, _root, venv = self.make_layout()
        with temporary:
            python = self.create_python(venv)
            self.write_state(venv, ["core", "parakeet"])

            with mock.patch.object(backend_environment.subprocess, "run", return_value=subprocess.CompletedProcess([], 0)), \
                 mock.patch.object(backend_environment, "run_pip") as run_pip, \
                 mock.patch.object(backend_environment, "verify_profiles") as verify_profiles:
                backend_environment.install(venv, "parakeet")

            verify_profiles.assert_called_once_with(python, {"core", "parakeet"})
            run_pip.assert_not_called()


class RemoteCodeGuardTests(unittest.TestCase):
    def guarded_environment(self):
        env = os.environ.copy()
        env.pop("TARE_ALLOW_REMOTE_CODE", None)
        env.pop("TARE_ALLOW_CANARY_REMOTE_CODE", None)
        env["PYTHONDONTWRITEBYTECODE"] = "1"
        return env

    def test_canary_transcription_refuses_before_canary_import_or_output(self):
        with tempfile.TemporaryDirectory() as directory:
            output = Path(directory) / "result.json"
            result = subprocess.run(
                [
                    sys.executable,
                    "script/mlx_transcribe.py",
                    "--model",
                    manage_models.CANARY_MODEL_ID,
                    "--audio",
                    str(Path(directory) / "missing.aiff"),
                    "--output",
                    str(output),
                ],
                cwd=Path(__file__).resolve().parents[1],
                env=self.guarded_environment() | {"TARE_ALLOW_REMOTE_CODE": "1"},
                text=True,
                capture_output=True,
            )
            self.assertEqual(result.returncode, 3)
            self.assertIn("set TARE_ALLOW_CANARY_REMOTE_CODE=1", result.stderr)
            self.assertFalse(output.exists())

    def test_manager_download_refuses_remote_code_models_before_huggingface_import(self):
        for model, variable in (
            (manage_models.CANARY_MODEL_ID, "TARE_ALLOW_CANARY_REMOTE_CODE=1"),
            (manage_models.MOSS_MODEL_ID, "TARE_ALLOW_REMOTE_CODE=1"),
        ):
            with self.subTest(model=model):
                result = subprocess.run(
                    [sys.executable, "script/manage_models.py", "--action", "download", "--model", model],
                    cwd=Path(__file__).resolve().parents[1],
                    env=self.guarded_environment(),
                    text=True,
                    capture_output=True,
                )
                self.assertEqual(result.returncode, 3)
                self.assertIn(f"set {variable}", result.stderr)

    def test_usability_refuses_canary_before_snapshot_or_backend_checks(self):
        with tempfile.TemporaryDirectory() as directory, mock.patch.dict(os.environ, {}, clear=True):
            usable, message = manage_models.usability_for(manage_models.CANARY_MODEL_ID, Path(directory))
            self.assertFalse(usable)
            self.assertIn("TARE_ALLOW_CANARY_REMOTE_CODE=1", message)

    def test_remote_code_environment_positive_forms_are_model_specific(self):
        cases = (
            (manage_models.CANARY_MODEL_ID, "TARE_ALLOW_CANARY_REMOTE_CODE", manage_models.MOSS_MODEL_ID),
            (manage_models.MOSS_MODEL_ID, "TARE_ALLOW_REMOTE_CODE", manage_models.CANARY_MODEL_ID),
        )
        for allowed_model, variable, refused_model in cases:
            for value in ("1", "true", "yes", " TRUE "):
                with self.subTest(model=allowed_model, value=value):
                    with mock.patch.dict(os.environ, {variable: value}, clear=True):
                        self.assertIsNone(manage_models.remote_code_refusal(allowed_model))
                        self.assertIsNotNone(manage_models.remote_code_refusal(refused_model))


if __name__ == "__main__":
    unittest.main()
