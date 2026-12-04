from contextlib import contextmanager, redirect_stderr, redirect_stdout
import fcntl
import importlib.util
import io
import json
import os
from pathlib import Path
import shutil
import signal
import subprocess
import sys
import tempfile
import time
import unittest
from unittest.mock import patch

SCRIPT = Path(__file__).with_name("onboarding_vm.py")
SPEC = importlib.util.spec_from_file_location("onboarding_vm", SCRIPT)
onboarding_vm = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(onboarding_vm)
BASE = {"Name": "base-macos-27", "Source": "local", "State": "stopped", "Running": False}
FAKE_TOOLS = Path(__file__).with_name("fixtures") / "onboarding_fake_tools.py"


class LauncherFixture:
    def __init__(self, root):
        root = root.resolve()
        self.root = root
        self.repo = root / "example checkout"
        self.script = self.repo / "scripts/tests/onboarding_vm.py"
        self.script.parent.mkdir(parents=True)
        shutil.copy2(SCRIPT, self.script)
        self.app = root / "external builds" / "Juggler.app"
        binaries = self.app / "Contents/MacOS"
        binaries.mkdir(parents=True)
        for name in ("Juggler", "hooklinesinker"):
            binary = binaries / name
            binary.touch()
            binary.chmod(0o755)
        framework = self.app / "Contents/Frameworks/Sparkle.framework"
        version = framework / "Versions/B"
        version.mkdir(parents=True)
        (version / "Sparkle").write_bytes(b"fixture")
        (version / "Sparkle").chmod(0o755)
        (framework / "Versions/Current").symlink_to("B")
        (framework / "Sparkle").symlink_to("Versions/Current/Sparkle")
        self.bin = root / "bin"
        self.bin.mkdir()
        program = self.bin / "fake_tools"
        shutil.copyfile(FAKE_TOOLS, program)
        program.chmod(0o755)
        for name in ("tart", "memory_pressure", "defaults", "open"):
            (self.bin / name).symlink_to(program)
        self.tart_home = root / "fake-tart-home"
        (self.tart_home / "vms").mkdir(parents=True)
        self.env = {
            **os.environ,
            "PATH": str(self.bin) + os.pathsep + os.environ["PATH"],
            "TART_HOME": str(self.tart_home),
            "ONBOARDING_TEST_ROOT": str(root),
        }
        self.configure()

    def configure(self, **settings):
        (self.root / "settings.json").write_text(json.dumps({"vms": [BASE], "free": 50, **settings}))

    def argv(self, app=None):
        return [sys.executable, str(self.script), str(self.app if app is None else app)]

    def run(self, app=None):
        return subprocess.run(self.argv(app), env=self.env, text=True, capture_output=True, timeout=30)

    @contextmanager
    def start(self):
        with subprocess.Popen(self.argv(), env=self.env, text=True,
                              stdout=subprocess.PIPE, stderr=subprocess.PIPE) as process:
            try:
                yield process
            finally:
                if process.poll() is None:
                    process.kill()
                    (self.root / "release-clone").touch()
                    (self.root / "allow-shutdown").touch()
                    (self.root / "shutdown").touch()
                    process.communicate(timeout=10)

    def commands(self, tool):
        trace = self.root / "commands.jsonl"
        entries = [json.loads(line) for line in trace.read_text().splitlines()] if trace.exists() else []
        return [entry for entry in entries if entry["tool"] == tool]

    def tart(self, action):
        return [entry["args"][1:] for entry in self.commands("tart") if entry["args"][0] == action]

    def clone_name(self):
        return self.tart("clone")[-1][-1]

    def clone_path(self):
        return self.tart_home / "vms" / self.clone_name()


class OnboardingVMTests(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory(prefix="juggler onboarding tests ")
        self.addCleanup(directory.cleanup)
        self.fixture = LauncherFixture(Path(directory.name))

    def wait_for_marker(self, name, process):
        deadline = time.monotonic() + 15
        while not (self.fixture.root / name).exists():
            if time.monotonic() >= deadline or process.poll() is not None:
                self.fail(f"Launcher did not reach {name} (status: {process.poll()})")
            time.sleep(0.05)

    def test_stages_the_app_and_launches_it_in_the_disposable_guest(self):
        result = self.fixture.run()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("guest accepted app launch", result.stdout)
        name = self.fixture.clone_name()
        self.assertTrue(name.startswith("juggler-onboarding-"))
        self.assertEqual(self.fixture.tart("clone"), [[BASE["Name"], name]])
        clone, = (entry for entry in self.fixture.commands("tart") if entry["args"][0] == "clone")
        self.assertEqual(clone["no_auto_prune"], "1")
        shared = self.fixture.repo / "build/onboarding-vm" / name
        self.assertEqual(self.fixture.tart("run"), [
            ["--capture-system-keys", "--no-clipboard", f"--dir=shared:{shared}:ro", name],
        ])
        install, open_app = (args for args in self.fixture.tart("exec") if args[1] != "/bin/test")
        self.assertEqual(install[0], name)
        self.assertEqual(install[-2:], ["/Volumes/My Shared Files/shared/Juggler.tar", "/Applications/Juggler.app"])
        self.assertEqual(open_app, [name, "/usr/bin/open", "-a", "/Applications/Juggler.app"])
        self.assertEqual(self.fixture.tart("delete"), [[name]])
        self.assertEqual(list(shared.parent.iterdir()), [])
        self.assertTrue(self.fixture.app.is_dir())

    def test_missing_app_fails_before_touching_tart(self):
        result = self.fixture.run(self.fixture.root / "missing.app")
        self.assertEqual(result.returncode, 1)
        self.assertIn("No built Juggler with hooklinesinker", result.stderr)
        self.assertEqual(self.fixture.commands("tart"), [])

    def test_cached_image_is_not_used_as_a_local_base(self):
        self.fixture.configure(vms=[{**BASE, "Source": "OCI"}])
        result = self.fixture.run()
        self.assertEqual(result.returncode, 1)
        self.assertIn("Expected a stopped local base-macos-27 image", result.stderr)
        self.assertEqual([entry["args"][0] for entry in self.fixture.commands("tart")], ["list"])

    def test_refuses_to_start_a_third_vm(self):
        guests = [{**BASE, "Name": name, "State": "running", "Running": True} for name in ("one", "two")]
        self.fixture.configure(vms=[BASE, *guests])
        result = self.fixture.run()
        self.assertEqual(result.returncode, 1)
        self.assertIn("Two VMs are already running", result.stderr)
        self.assertEqual([entry["args"][0] for entry in self.fixture.commands("tart")], ["list"])

    def test_refuses_to_clone_under_memory_pressure(self):
        self.fixture.configure(free=19)
        result = self.fixture.run()
        self.assertEqual(result.returncode, 1)
        self.assertIn("Host memory is only 19% free", result.stderr)
        self.assertEqual([entry["args"][0] for entry in self.fixture.commands("tart")], ["list"])

    def test_memory_command_failure_reports_the_command(self):
        self.fixture.configure(memory_error=True)
        result = self.fixture.run()
        self.assertEqual(result.returncode, 1)
        self.assertIn("memory_pressure exited with status 5", result.stderr)

    def test_refuses_to_boot_if_other_vms_take_the_last_slot(self):
        guests = [{**BASE, "Name": name, "State": "running", "Running": True} for name in ("one", "two")]
        self.fixture.configure(vms=[BASE, guests[0]], after_set_vms=[BASE, *guests])
        result = self.fixture.run()
        self.assertEqual(result.returncode, 1)
        self.assertIn("Two VMs are already running", result.stderr)
        self.assertEqual(self.fixture.tart("run"), [])
        self.assertEqual(self.fixture.tart("delete"), [[self.fixture.clone_name()]])

    def test_refuses_to_boot_if_memory_falls_below_the_threshold(self):
        self.fixture.configure(after_set_free=19)
        result = self.fixture.run()
        self.assertEqual(result.returncode, 1)
        self.assertIn("Host memory is only 19% free", result.stderr)
        self.assertEqual(self.fixture.tart("run"), [])
        self.assertEqual(self.fixture.tart("delete"), [[self.fixture.clone_name()]])

    def test_refuses_to_start_while_another_launcher_is_booting(self):
        with (self.fixture.tart_home / ".juggler-onboarding.lock").open("a") as startup:
            fcntl.flock(startup, fcntl.LOCK_EX)
            with (patch.dict(os.environ, self.fixture.env),
                  patch.object(onboarding_vm, "command", wraps=onboarding_vm.command) as commands,
                  self.assertRaisesRegex(RuntimeError, "Another onboarding VM is starting")):
                onboarding_vm.launch(self.fixture.app, self.fixture.repo, self.fixture.tart_home, onboarding_vm.Interrupts())
            self.assertFalse(any(call.args[0] == "tar" for call in commands.call_args_list))
            result = self.fixture.run()
        self.assertEqual(result.returncode, 1)
        self.assertIn("Another onboarding VM is starting", result.stderr)
        self.assertEqual(self.fixture.tart("clone"), [])

    def test_rejected_clone_does_not_delete_a_same_name_vm(self):
        self.fixture.configure(clone_error=True)
        result = self.fixture.run()
        self.assertEqual(result.returncode, 1)
        self.assertIn(f"Clone creation was not verified for {self.fixture.clone_name()}", result.stderr)
        self.assertIn("tart clone exited with status 6", result.stderr)
        self.assertTrue((self.fixture.clone_path() / "foreign-state").is_file())
        self.assertEqual(self.fixture.tart("delete"), [])

    def test_clone_timeout_does_not_authorize_cleanup(self):
        shared = self.fixture.root / "ambiguous-clone"
        vm = self.fixture.tart_home / "vms" / shared.name
        vm.mkdir()
        failure = subprocess.TimeoutExpired(("tart", "clone", BASE["Name"], shared.name), 90)
        stderr = io.StringIO()
        with (patch.object(onboarding_vm, "list_vms", return_value=[BASE]),
              patch.object(onboarding_vm, "command", side_effect=failure) as command,
              redirect_stdout(io.StringIO()), redirect_stderr(stderr), self.assertRaises(subprocess.TimeoutExpired)):
            with onboarding_vm.startup_lock(self.fixture.tart_home) as startup:
                onboarding_vm.run_guest(shared, self.fixture.tart_home, onboarding_vm.Interrupts(), startup)
        self.assertIn(f"Clone creation was not verified for {shared.name}", stderr.getvalue())
        self.assertEqual([call.args for call in command.call_args_list], [failure.cmd])

    def test_cancellation_during_clone_discards_it_after_creation_is_confirmed(self):
        self.fixture.configure(hold_clone=True)
        with self.fixture.start() as process:
            self.wait_for_marker("cloning", process)
            process.send_signal(signal.SIGINT)
            (self.fixture.root / "release-clone").touch()
            stdout, stderr = process.communicate(timeout=10)
        self.assertEqual(process.returncode, 130, (stdout, stderr))
        self.assertEqual(self.fixture.tart("run"), [])
        self.assertEqual(self.fixture.tart("delete"), [[self.fixture.clone_name()]])

    def test_replaced_clone_name_is_not_deleted(self):
        self.fixture.configure(replace_on_shutdown=True)
        result = self.fixture.run()
        self.assertEqual(result.returncode, 1)
        self.assertIn("no longer refers to the clone created by this run", result.stderr)
        self.assertTrue((self.fixture.clone_path() / "foreign-state").is_file())
        self.assertEqual(self.fixture.tart("delete"), [])

    def test_discards_the_clone_without_listing_other_vms(self):
        self.fixture.configure(inventory_error_after_boot=True)
        result = self.fixture.run()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(self.fixture.tart("delete"), [[self.fixture.clone_name()]])

    def test_cleans_up_when_boot_exits_early(self):
        self.fixture.configure(boot_error=True)
        result = self.fixture.run()
        self.assertEqual(result.returncode, 1)
        self.assertIn("Tart exited with status 7", result.stderr)
        self.assertEqual(self.fixture.tart("delete"), [[self.fixture.clone_name()]])

    def test_stops_and_deletes_the_clone_after_install_failure(self):
        self.fixture.configure(install_error=True)
        result = self.fixture.run()
        self.assertEqual(result.returncode, 1)
        self.assertIn("guest copy failed", result.stderr)
        self.assertTrue((self.fixture.root / "stopping").is_file())
        self.assertEqual(self.fixture.tart("delete"), [[self.fixture.clone_name()]])

    def test_dangling_sparkle_link_prevents_opening(self):
        (self.fixture.app / "Contents/Frameworks/Sparkle.framework/Versions/B/Sparkle").unlink()
        result = self.fixture.run()
        self.assertEqual(result.returncode, 1)
        self.assertIn("Incomplete guest installation: Contents/Frameworks/Sparkle.framework/Sparkle", result.stderr)
        self.assertFalse(any(args[1] == "/usr/bin/open" for args in self.fixture.tart("exec")))
        self.assertEqual(self.fixture.tart("delete"), [[self.fixture.clone_name()]])

    def test_waits_for_the_share_before_installing(self):
        self.fixture.configure(hold_share=True)
        with self.fixture.start() as process:
            self.wait_for_marker("share-pending", process)
            self.assertTrue(all(args[1] == "/bin/test" for args in self.fixture.tart("exec")))
            (self.fixture.root / "share-ready").touch()
            stdout, stderr = process.communicate(timeout=10)
        self.assertEqual(process.returncode, 0, stderr)
        self.assertIn("guest accepted app launch", stdout)
        commands = [args[1] for args in self.fixture.tart("exec")]
        *probes, install, open_app = commands
        self.assertGreaterEqual(len(probes), 2)
        self.assertTrue(all(probe == "/bin/test" for probe in probes))
        self.assertEqual((install, open_app), ("/usr/bin/env", "/usr/bin/open"))

    def test_existing_app_or_preferences_prevent_installation_and_opening(self):
        for dirty in ("existing_app", "existing_preferences"):
            with self.subTest(dirty=dirty), tempfile.TemporaryDirectory() as directory:
                fixture = LauncherFixture(Path(directory))
                fixture.configure(**{dirty: True})
                result = fixture.run()
                self.assertEqual(result.returncode, 1)
                self.assertIn("Expected a guest without Juggler or its preferences", result.stderr)
                self.assertFalse(any(args[1] == "/usr/bin/open" for args in fixture.tart("exec")))
                self.assertEqual(fixture.tart("delete"), [[fixture.clone_name()]])

    def test_walkthrough_expiry_stops_and_discards_the_owned_clone(self):
        self.fixture.configure(wait_for_interrupt=True)
        alarm = signal.alarm
        requests = []

        def accelerated_alarm(seconds):
            requests.append(seconds)
            return alarm(1 if seconds else 0)

        with (patch.dict(os.environ, self.fixture.env), patch.object(signal, "alarm", accelerated_alarm),
              redirect_stdout(io.StringIO()), self.assertRaisesRegex(RuntimeError, "three-hour walkthrough limit")):
            onboarding_vm.launch(self.fixture.app, self.fixture.repo / "stage", self.fixture.tart_home,
                                 onboarding_vm.Interrupts())
        self.assertEqual(requests, [10_800, 0])
        self.assertTrue((self.fixture.root / "stopping").exists())
        self.assertEqual(self.fixture.tart("delete"), [[self.fixture.clone_name()]])

    def test_failed_auto_open_leaves_the_guest_available_for_manual_opening(self):
        self.fixture.configure(open_error=True)
        with self.fixture.start() as process:
            self.wait_for_marker("opened", process)
            self.assertTrue((self.fixture.root / "running").is_file())
            (self.fixture.root / "shutdown").touch()
            stdout, stderr = process.communicate(timeout=10)
        self.assertEqual(process.returncode, 0, (stdout, stderr))
        self.assertIn("Open /Applications/Juggler.app in Finder inside the guest", stderr)
        self.assertEqual(self.fixture.tart("delete"), [[self.fixture.clone_name()]])

    def test_delete_failure_reports_the_owned_clone_for_manual_cleanup(self):
        self.fixture.configure(delete_error=True)
        result = self.fixture.run()
        self.assertEqual(result.returncode, 1)
        name = self.fixture.clone_name()
        self.assertIn(f"Cleanup failed for {name}", result.stderr)
        self.assertIn("verify ownership", result.stderr)
        self.assertTrue(self.fixture.clone_path().is_dir())

    def test_cleanup_failure_preserves_the_boot_error(self):
        self.fixture.configure(boot_error=True, delete_error=True)
        result = self.fixture.run()
        self.assertEqual(result.returncode, 1)
        self.assertIn("Tart exited with status 7", result.stderr)
        self.assertIn(f"Cleanup failed for {self.fixture.clone_name()}", result.stderr)

    def test_hangup_and_repeated_interrupts_discard_the_running_clone(self):
        self.fixture.configure(wait_for_interrupt=True, hold_shutdown=True)
        with self.fixture.start() as process:
            self.wait_for_marker("opened", process)
            process.send_signal(signal.SIGHUP)
            self.wait_for_marker("stopping", process)
            process.send_signal(signal.SIGINT)
            process.send_signal(signal.SIGTERM)
            (self.fixture.root / "allow-shutdown").touch()
            stdout, stderr = process.communicate(timeout=10)
        self.assertEqual(process.returncode, 130, (stdout, stderr))
        self.assertEqual(self.fixture.tart("delete"), [[self.fixture.clone_name()]])


if __name__ == "__main__":
    unittest.main()
