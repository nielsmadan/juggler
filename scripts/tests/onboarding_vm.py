import argparse
from contextlib import contextmanager
from datetime import datetime
import fcntl
import json
import os
from pathlib import Path
import re
import signal
import subprocess
import sys
import tempfile
import time

ROOT = Path(__file__).resolve().parents[2]
BASE = "base-macos-27"
ARCHIVE = "Juggler.tar"
SHARED_ARCHIVE = f"/Volumes/My Shared Files/shared/{ARCHIVE}"
GUEST_APP = "/Applications/Juggler.app"
INTERRUPT_SIGNALS = (signal.SIGINT, signal.SIGTERM, signal.SIGHUP)
INSTALL = """
set -eu
if [ -e "$2" ] || [ -L "$2" ] || defaults read com.nielsmadan.Juggler >/dev/null 2>&1; then
    echo 'Expected a guest without Juggler or its preferences. Check the base image.' >&2
    exit 1
fi
mkdir "$2"
tar -xf "$1" -C "$2"
for executable in Contents/MacOS/Juggler Contents/MacOS/hooklinesinker Contents/Frameworks/Sparkle.framework/Sparkle; do
    if ! [ -f "$2/$executable" ] || ! [ -x "$2/$executable" ]; then
        echo "Incomplete guest installation: $executable is missing or not executable." >&2
        exit 1
    fi
done
"""


def command(*args, timeout=90, **options):
    return subprocess.run(args, check=True, text=True, timeout=timeout, **options)


def list_vms():
    result = command("tart", "list", "--source", "local", "--format", "json", timeout=10, stdout=subprocess.PIPE)
    return json.loads(result.stdout)


def check_base(vms):
    if not any(vm["Source"] == "local" and vm["Name"] == BASE and vm["State"] == "stopped" for vm in vms):
        raise RuntimeError(f"Expected a stopped local {BASE} image. Check `tart list` and the macos-vm kit.")


def check_capacity(vms):
    if sum(vm["Running"] for vm in vms) >= 2:
        raise RuntimeError("Two VMs are already running. Wait for a slot before retrying.")

    memory = command("memory_pressure", timeout=10, stdout=subprocess.PIPE, env={**os.environ, "LC_ALL": "C"})
    free = re.search(r"^System-wide memory free percentage: (\d+)%$", memory.stdout, re.MULTILINE)
    if free is None:
        raise RuntimeError("Could not read the host's free memory percentage from memory_pressure.")
    if int(free[1]) < 20:
        raise RuntimeError(f"Host memory is only {free[1]}% free. Retry when it reaches 20%.")


def check_app(app):
    if not all(os.access(app / "Contents/MacOS" / binary, os.X_OK) and
               (app / "Contents/MacOS" / binary).is_file() for binary in ("Juggler", "hooklinesinker")):
        raise RuntimeError(f"No built Juggler with hooklinesinker at {app}. Pass a prebuilt Juggler.app.")


def wait_for_guest(name, runner):
    deadline = time.monotonic() + 90
    while (remaining := deadline - time.monotonic()) > 0:
        if runner.poll() is not None:
            raise RuntimeError(f"Tart exited with status {runner.returncode} before {name} was ready.")
        try:
            probe = subprocess.run(
                ("tart", "exec", name, "/bin/test", "-s", SHARED_ARCHIVE),
                timeout=min(5, remaining), stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
            )
            if probe.returncode == 0:
                return
        except subprocess.TimeoutExpired:
            pass
        time.sleep(min(2, max(0, deadline - time.monotonic())))
    raise RuntimeError(f"{name} did not mount the app share within 90 seconds. Check the guest window and Tart output.")


def describe_error(error):
    if isinstance(error, subprocess.SubprocessError):
        action = " ".join(error.cmd[:2] if error.cmd[0] == "tart" else error.cmd[:1])
        if isinstance(error, subprocess.TimeoutExpired):
            return f"{action} timed out after {error.timeout:g}s."
        return f"{action} exited with status {error.returncode}."
    return str(error)


class Interrupts:
    def __init__(self):
        self.requested = False
        self.enabled = False

    def request(self, *_):
        already_requested = self.requested
        self.requested = True
        if self.enabled and not already_requested:
            raise KeyboardInterrupt

    @contextmanager
    def cancellable(self):
        try:
            self.enabled = True
            if self.requested:
                raise KeyboardInterrupt
            yield
        finally:
            self.enabled = False


def verify_clone(path, owner):
    if not os.path.samestat(path.lstat(), os.fstat(owner)):
        raise RuntimeError(f"{path.name} no longer refers to the clone created by this run.")


def discard_clone(path, owner, runner, launch_error):
    try:
        if runner is not None and runner.poll() is None:
            # Tart handles SIGINT as a graceful stop request.
            runner.send_signal(signal.SIGINT)
            try:
                runner.wait(timeout=20)
            except subprocess.TimeoutExpired:
                runner.kill()
                runner.wait(timeout=10)
        verify_clone(path, owner)
        command("tart", "delete", path.name, timeout=15, start_new_session=True)
    except (OSError, subprocess.SubprocessError, RuntimeError) as error:
        message = (f"Cleanup failed for {path.name}: {describe_error(error)} "
                   "Check `tart list` and verify ownership before stopping or deleting anything.")
        if launch_error is None:
            raise RuntimeError(message) from error
        print(f"onboarding-vm: {message}", file=sys.stderr)
    finally:
        os.close(owner)


def install_and_open(name):
    command("tart", "exec", name, "/usr/bin/env", "PATH=/usr/bin:/bin", "/bin/sh", "-c",
            INSTALL, "onboarding-vm", SHARED_ARCHIVE, GUEST_APP)
    try:
        command("tart", "exec", name, "/usr/bin/open", "-a", GUEST_APP, timeout=20)
    except (OSError, subprocess.SubprocessError) as error:
        print(f"Could not open Juggler automatically: {describe_error(error)} "
              f"Open {GUEST_APP} in Finder inside the guest.", file=sys.stderr)
    else:
        print("Installed Juggler in the guest; macOS accepted the open request.", flush=True)


def wait_for_shutdown(runner):
    def expire(*_):
        raise RuntimeError("The three-hour walkthrough limit expired. Discarding the guest.")

    print("Shut down the guest or press Ctrl-C here to discard it. It expires in three hours.", flush=True)
    previous = signal.signal(signal.SIGALRM, expire)
    try:
        signal.alarm(10_800)
        if (status := runner.wait()) != 0:
            raise RuntimeError(f"Tart exited with status {status}.")
    finally:
        signal.alarm(0)
        signal.signal(signal.SIGALRM, previous)


@contextmanager
def startup_lock(tart_home):
    with (tart_home / ".juggler-onboarding.lock").open("a") as startup:
        try:
            fcntl.flock(startup, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError as error:
            raise RuntimeError("Another onboarding VM is starting. Retry once its guest is ready.") from error
        yield startup


def run_guest(shared, tart_home, interrupts, startup):
    name = shared.name
    path = tart_home / "vms" / name
    runner = owner = None
    with interrupts.cancellable():
        check_base(list_vms())
        print(f"Starting disposable VM {name} from {BASE}…", flush=True)
    try:
        command("tart", "clone", BASE, name, start_new_session=True,
                env={**os.environ, "TART_NO_AUTO_PRUNE": "1"})
        owner = os.open(path, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW)
        with interrupts.cancellable():
            verify_clone(path, owner)
            command("tart", "set", name, "--memory", "8192", timeout=15)
            check_capacity(list_vms())
            verify_clone(path, owner)
        runner = subprocess.Popen(
            ("tart", "run", "--capture-system-keys", "--no-clipboard", f"--dir=shared:{shared}:ro", name),
            stdin=subprocess.DEVNULL, start_new_session=True,
        )
        with interrupts.cancellable():
            wait_for_guest(name, runner)
            fcntl.flock(startup, fcntl.LOCK_UN)
            verify_clone(path, owner)
            install_and_open(name)
            wait_for_shutdown(runner)
    finally:
        if owner is None:
            print(f"Clone creation was not verified for {name}. Left any VM with that name untouched.",
                  file=sys.stderr)
        else:
            discard_clone(path, owner, runner, sys.exc_info()[1])


def launch(app, staging_root, tart_home, interrupts):
    with interrupts.cancellable():
        check_app(app)
        vms = list_vms()
        check_base(vms)
        check_capacity(vms)
    staging_root.mkdir(parents=True, exist_ok=True)
    prefix = f"juggler-onboarding-{datetime.now():%Y%m%d-%H%M%S}-"
    with startup_lock(tart_home) as startup, tempfile.TemporaryDirectory(prefix=prefix, dir=staging_root) as directory:
        shared = Path(directory)
        if ":" in directory:
            raise RuntimeError("Tart uses ':' to delimit share options. Use a checkout path without colons.")
        with interrupts.cancellable():
            command("tar", "-cf", shared / ARCHIVE, "-C", app, ".")
        run_guest(shared, tart_home, interrupts, startup)


def main(argv=None):
    parser = argparse.ArgumentParser(description="Open a built Juggler.app in a fresh, disposable Tart VM.")
    parser.add_argument("app", type=Path, help="Path to a built Juggler.app")
    args = parser.parse_args(argv)
    interrupts = Interrupts()
    handlers = {sig: signal.signal(sig, interrupts.request) for sig in INTERRUPT_SIGNALS}
    try:
        tart_home = Path(os.environ.get("TART_HOME", Path.home() / ".tart")).resolve()
        launch(args.app.expanduser().resolve(), ROOT / "build/onboarding-vm", tart_home, interrupts)
    except KeyboardInterrupt:
        return 130
    except (OSError, subprocess.SubprocessError, ValueError, RuntimeError) as error:
        print(f"onboarding-vm: {describe_error(error)}", file=sys.stderr)
        return 1
    finally:
        for sig, handler in handlers.items():
            signal.signal(sig, handler)
    return 130 if interrupts.requested else 0


if __name__ == "__main__":
    sys.exit(main())
