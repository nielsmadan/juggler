#!/usr/bin/env python3
import json
import os
from pathlib import Path
import shutil
import signal
import subprocess
import sys
import time

tool = Path(sys.argv[0]).name
args = sys.argv[1:]
root = Path(os.environ["ONBOARDING_TEST_ROOT"])
settings = json.loads((root / "settings.json").read_text())
with (root / "commands.jsonl").open("a") as log:
    entry = {"tool": tool, "args": args}
    if tool == "tart" and args[0] == "clone":
        entry["no_auto_prune"] = os.environ.get("TART_NO_AUTO_PRUNE")
    log.write(json.dumps(entry) + "\n")

configured = (root / "configured").exists()
if tool == "memory_pressure":
    if settings.get("memory_error"):
        sys.exit(5)
    free = settings.get("after_set_free", settings["free"]) if configured else settings["free"]
    print(f"System-wide memory free percentage: {free}%")
    sys.exit()
if tool == "defaults":
    assert args == ["read", "com.nielsmadan.Juggler"]
    sys.exit(0 if settings.get("existing_preferences") else 1)
if tool == "open":
    sys.exit("Test opens must go through fake Tart")

action = args[0]
clone = root / "clone"
vms_dir = Path(os.environ["TART_HOME"]) / "vms"
running = root / "running"
shutdown = root / "shutdown"
if action == "list":
    if settings.get("inventory_error_after_boot") and (root / "booted").exists():
        sys.exit(8)
    vms = settings.get("after_set_vms", settings["vms"]) if configured else settings["vms"]
    if clone.exists():
        state = "running" if running.exists() else "stopped"
        vms.append({"Name": clone.read_text(), "Source": "local", "State": state, "Running": state == "running"})
    print(json.dumps(vms))
elif action == "clone":
    destination = vms_dir / args[-1]
    destination.mkdir()
    clone.write_text(args[-1])
    shutdown.unlink(missing_ok=True)
    if settings.get("clone_error"):
        (destination / "foreign-state").touch()
        sys.exit(6)
    if settings.get("hold_clone"):
        (root / "cloning").touch()
        deadline = time.monotonic() + 10
        while not (root / "release-clone").exists() and time.monotonic() < deadline:
            time.sleep(0.02)
elif action == "set":
    assert args[1] == clone.read_text()
    (root / "configured").touch()
elif action == "run":
    assert args[-1] == clone.read_text()
    if settings.get("boot_error"):
        sys.exit(7)
    share = Path(next(arg for arg in args if arg.startswith("--dir=shared:")).removeprefix("--dir=shared:")[:-3])
    assert list(share.iterdir()) == [share / "Juggler.tar"]
    (root / "mounted-archive").write_text(str(share / "Juggler.tar"))
    stopping = root / "stopping"
    signal.signal(signal.SIGINT, lambda *_: stopping.touch())
    (root / "booted").touch()
    running.touch()
    try:
        deadline = time.monotonic() + 30
        while not (shutdown.exists() or stopping.exists()) and root.exists() and time.monotonic() < deadline:
            time.sleep(0.02)
        if settings.get("hold_shutdown") and stopping.exists():
            while not (root / "allow-shutdown").exists() and root.exists() and time.monotonic() < deadline:
                time.sleep(0.02)
    finally:
        running.unlink(missing_ok=True)
    if settings.get("replace_on_shutdown"):
        vm_dir = vms_dir / args[-1]
        vm_dir.rename(vm_dir.with_suffix(".original"))
        vm_dir.mkdir()
        (vm_dir / "foreign-state").touch()
elif action == "exec":
    assert args[1] == clone.read_text()
    guest_app = vms_dir / args[1] / "Applications/Juggler.app"
    if args[2] == "/bin/test":
        assert args[3:] == ["-s", "/Volumes/My Shared Files/shared/Juggler.tar"]
        if settings.get("hold_share") and not (root / "share-ready").exists():
            (root / "share-pending").touch()
            sys.exit(1)
        sys.exit(0 if running.exists() else 1)
    if args[2:5] == ["/usr/bin/env", "PATH=/usr/bin:/bin", "/bin/sh"]:
        if settings.get("install_error"):
            print("guest copy failed", file=sys.stderr)
            sys.exit(3)
        guest_app.parent.mkdir(exist_ok=True)
        if settings.get("existing_app"):
            guest_app.mkdir()
        source = (root / "mounted-archive").read_text()
        sys.exit(subprocess.run([*args[4:8], source, str(guest_app)]).returncode)
    assert args[2:] == ["/usr/bin/open", "-a", "/Applications/Juggler.app"]
    assert (guest_app / "Contents/MacOS/Juggler").is_file()
    framework = guest_app / "Contents/Frameworks/Sparkle.framework"
    assert os.readlink(framework / "Versions/Current") == "B"
    assert os.readlink(framework / "Sparkle") == "Versions/Current/Sparkle"
    assert (framework / "Sparkle").read_bytes() == b"fixture"
    (root / "opened").touch()
    if settings.get("open_error"):
        sys.exit(9)
    print("guest accepted app launch")
    if not settings.get("wait_for_interrupt"):
        shutdown.touch()
elif action == "delete":
    assert args[1] == clone.read_text()
    assert not running.exists()
    if settings.get("delete_error"):
        sys.exit(4)
    shutil.rmtree(vms_dir / args[1])
    clone.unlink()
else:
    sys.exit(f"Unknown fake Tart command: {args}")
