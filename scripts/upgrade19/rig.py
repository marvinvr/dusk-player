#!/usr/bin/env python3
"""1.9 capture and upgrade rig (equal-accounts plan §8.3, package EA-T0).

See scripts/upgrade19/README.md for the procedure. Short version:

  rig.py build 1.9 --ref origin/release/1.9      # and: build main --ref origin/main
  rig.py sim create base-iphone iphone           # named simulators, kept in state.json
  rig.py install base-iphone 1.9
  rig.py driver start base-iphone                # UI driver (XCUITest, command files)
  rig.py signin base-iphone                      # prints the plex.tv/link code
  rig.py capture base-iphone <dir>               # defaults, files, keychain names
  rig.py sim clone base-iphone a-iphone          # the reusable 1.9 state
  rig.py upgrade a-iphone main --variant a       # disposable clone + main + "after" + diff
  rig.py fixture <capture dir> --variant a ...   # stripped fixture into DuskTests/Fixtures/Upgrade19

State (worktrees, derived data, simulator names, mock pids) lives in
$DUSK_UPGRADE19_HOME (default ~/.cache/dusk-upgrade19). Captures and
screenshots go to $DUSK_UPGRADE19_QA (default ~/dusk-qa/equal-accounts/EA-T0).
Neither is in the repository: clones and captures of a real sign-in hold a
real token.
"""
import argparse
import datetime
import hashlib
import json
import os
import plistlib
import re
import shutil
import signal
import subprocess
import sys
import time
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
HERE = ROOT / "scripts" / "upgrade19"
RIG = Path(os.environ.get("DUSK_UPGRADE19_HOME", Path.home() / ".cache" / "dusk-upgrade19"))
QA = Path(os.environ.get("DUSK_UPGRADE19_QA", Path.home() / "dusk-qa" / "equal-accounts" / "EA-T0"))
STATE = RIG / "state.json"
MANIFEST = ROOT / "scripts" / "parity" / "baseline" / "manifest.json"
BUNDLE_ID = "com.dusk-player.app"
SIM_PREFIX = "Dusk U19 "
MOCK_PORTS = {"home": 47930, "single": 47940, "iptv": 47950}
IPTV_PLAYLIST = f"http://127.0.0.1:{47950}/playlist.m3u"
IPTV_GUIDE = f"http://127.0.0.1:{47950}/guide.xml"
SDK = {"iphone": "iphonesimulator", "ipad": "iphonesimulator", "tv": "appletvsimulator"}
SCHEME = {"iphonesimulator": ("Dusk", "generic/platform=iOS Simulator"),
          "appletvsimulator": ("Dusk-tvOS", "generic/platform=tvOS Simulator")}
APP_DIR = {"iphonesimulator": "Debug-iphonesimulator", "appletvsimulator": "Debug-appletvsimulator"}


def log(message):
    print(f"[{datetime.datetime.now():%H:%M:%S}] {message}", flush=True)


def run(cmd, timeout=300, check=True, **kwargs):
    kwargs.setdefault("text", True)
    result = subprocess.run([str(c) for c in cmd], capture_output=True, timeout=timeout, **kwargs)
    if check and result.returncode:
        stderr = result.stderr if isinstance(result.stderr, str) else result.stderr.decode(errors="replace")
        raise SystemExit(f"command failed ({result.returncode}): {' '.join(map(str, cmd))}\n{stderr[-4000:]}")
    return result


def load_state():
    if STATE.exists():
        return json.loads(STATE.read_text())
    return {"sims": {}, "builds": {}}


def save_state(state):
    RIG.mkdir(parents=True, exist_ok=True)
    STATE.write_text(json.dumps(state, indent=2, sort_keys=True) + "\n")


def devices():
    return json.loads(MANIFEST.read_text())["devices"]


# -- builds --------------------------------------------------------------------------

def frameworks_source():
    """The pinned VLCKit / DuskDovi binaries are git-ignored; take them from this
    checkout (or the clone its Frameworks entries link to)."""
    found = {}
    for name in ("MobileVLCKit", "TVVLCKit", "DuskDovi", "VLCKit"):
        path = ROOT / "Frameworks" / f"{name}.xcframework"
        if path.exists():
            found[name] = path.resolve()
    missing = {"MobileVLCKit", "TVVLCKit", "DuskDovi"} - set(found)
    if missing:
        raise SystemExit(f"Frameworks/ lacks {sorted(missing)}: run ci_scripts/install_vlckit.sh and "
                         "ci_scripts/install_dusk_dovi.sh in this checkout first")
    return found


def cmd_build(args):
    state = load_state()
    src = RIG / f"src-{args.label}"
    if not src.exists():
        run(["git", "-C", ROOT, "worktree", "add", "--detach", src, args.ref])
    else:
        run(["git", "-C", src, "checkout", "--detach", args.ref])
    commit = run(["git", "-C", src, "rev-parse", "HEAD"]).stdout.strip()
    for name, path in frameworks_source().items():
        link = src / "Frameworks" / f"{name}.xcframework"
        if not link.exists():
            link.symlink_to(path)
    run(["xcodegen", "generate"], cwd=src, timeout=600)
    apps = {}
    for sdk in sorted(set(SDK.values())):
        scheme, destination = SCHEME[sdk]
        derived = RIG / "dd" / f"{args.label}-{sdk}"
        build_log = RIG / "logs" / f"build-{args.label}-{sdk}.log"
        build_log.parent.mkdir(parents=True, exist_ok=True)
        log(f"building {args.label} ({commit[:8]}) {scheme} → {build_log}")
        with build_log.open("w") as out:
            code = subprocess.call(["xcodebuild", "-project", "Dusk.xcodeproj", "-scheme", scheme,
                                    "-configuration", "Debug", "-destination", destination,
                                    "-derivedDataPath", str(derived), "ARCHS=arm64", "ONLY_ACTIVE_ARCH=YES",
                                    "build"], cwd=src, stdout=out, stderr=subprocess.STDOUT, timeout=3600)
        if code:
            raise SystemExit(f"build failed: {build_log}")
        apps[sdk] = str(derived / "Build" / "Products" / APP_DIR[sdk] / "Dusk.app")
    state["builds"][args.label] = {"ref": args.ref, "commit": commit, "apps": apps,
                                   "built": datetime.datetime.now().isoformat(timespec="seconds")}
    save_state(state)
    log(f"{args.label}: {commit}")


def app_path(state, label, platform):
    build = state["builds"].get(label) or sys.exit(f"no build '{label}': rig.py build {label} --ref …")
    return build["apps"][SDK[platform]]


# -- simulators ----------------------------------------------------------------------

def sim(state, name):
    entry = state["sims"].get(name) or sys.exit(f"no simulator '{name}' (rig.py sim ls)")
    return entry


def simctl(*args, **kwargs):
    return run(["xcrun", "simctl", *args], **kwargs)


def boot(udid, platform):
    if '"state" : "Booted"' not in simctl("list", "devices", udid, "-j").stdout.replace(" ", " "):
        simctl("boot", udid, check=False, timeout=180)
    simctl("bootstatus", udid, "-b", timeout=300)
    simctl("ui", udid, "appearance", "dark", check=False)
    if platform != "tv":
        simctl("status_bar", udid, "override", "--time", "9:41", "--dataNetwork", "wifi", "--wifiMode", "active",
               "--wifiBars", "3", "--batteryState", "charged", "--batteryLevel", "100", check=False)


def cmd_sim(args):
    state = load_state()
    if args.action == "ls":
        for name, entry in sorted(state["sims"].items()):
            print(f"{name:24} {entry['udid']} {entry['platform']:6} {entry.get('note', '')}")
        return
    if args.action == "create":
        spec = devices()[args.platform]
        udid = simctl("create", SIM_PREFIX + args.name, spec["device_type"], spec["runtime"]).stdout.strip()
        state["sims"][args.name] = {"udid": udid, "platform": args.platform,
                                    "created": datetime.datetime.now().isoformat(timespec="seconds")}
        save_state(state)
        boot(udid, args.platform)
        log(f"{args.name}: {udid} booted; letting first-boot daemons settle")
        time.sleep(20)
    elif args.action == "boot":
        entry = sim(state, args.name)
        boot(entry["udid"], entry["platform"])
    elif args.action == "shutdown":
        simctl("shutdown", sim(state, args.name)["udid"], check=False, timeout=180)
    elif args.action == "clone":
        entry = sim(state, args.name)
        simctl("shutdown", entry["udid"], check=False, timeout=180)
        udid = simctl("clone", entry["udid"], SIM_PREFIX + args.target, timeout=900).stdout.strip()
        state["sims"][args.target] = {"udid": udid, "platform": entry["platform"], "from": args.name,
                                      "installed": entry.get("installed"),
                                      "note": args.note or "",
                                      "created": datetime.datetime.now().isoformat(timespec="seconds")}
        save_state(state)
        log(f"{args.target}: clone of {args.name} → {udid}")
    elif args.action == "rm":
        entry = sim(state, args.name)
        simctl("shutdown", entry["udid"], check=False, timeout=180)
        simctl("delete", entry["udid"], check=False, timeout=300)
        del state["sims"][args.name]
        save_state(state)
        log(f"{args.name}: deleted")
    elif args.action == "note":
        sim(state, args.name)["note"] = args.note or ""
        save_state(state)


def cmd_install(args):
    state = load_state()
    entry = sim(state, args.sim)
    boot(entry["udid"], entry["platform"])
    simctl("terminate", entry["udid"], BUNDLE_ID, check=False)
    simctl("install", entry["udid"], app_path(state, args.label, entry["platform"]), timeout=600)
    entry["installed"] = args.label
    save_state(state)
    log(f"{args.sim}: installed {args.label} ({state['builds'][args.label]['commit'][:8]})")


def launch_arguments(platform, mock=None, offline=False, extra=()):
    out = ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
    if platform == "tv":
        out += ["-showsClock", "<false/>"]
    if mock in ("home", "single"):
        out += ["-DuskScreenshotMode", "YES", "-DuskScreenshotPlexTV", f"http://127.0.0.1:{MOCK_PORTS[mock]}",
                "-DuskScreenshotMute", "1"]
    if offline:
        out += ["-DuskDebugNetwork", "offline"]
    return out + list(extra)


def cmd_launch(args):
    state = load_state()
    entry = sim(state, args.sim)
    boot(entry["udid"], entry["platform"])
    simctl("terminate", entry["udid"], BUNDLE_ID, check=False)
    arguments = launch_arguments(entry["platform"], args.mock, args.offline, args.extra)
    simctl("launch", entry["udid"], BUNDLE_ID, *arguments, timeout=120)
    log(f"{args.sim}: launched {' '.join(arguments)}")
    if (driver_dir(args.sim) / "driver.ready").exists():
        # XCTest only follows a process it was pointed at after it started.
        time.sleep(2)
        ui(args.sim, "activate")


def cmd_terminate(args):
    entry = sim(load_state(), args.sim)
    simctl("terminate", entry["udid"], BUNDLE_ID, check=False)


def cmd_shot(args):
    entry = sim(load_state(), args.sim)
    Path(args.png).parent.mkdir(parents=True, exist_ok=True)
    simctl("io", entry["udid"], "screenshot", "--type=png", args.png, timeout=60)
    log(f"{args.sim}: {args.png}")


# -- mock ------------------------------------------------------------------------------

def cmd_mock(args):
    pid_file = RIG / f"mock-{args.kind}.pid"
    if args.action == "stop":
        if pid_file.exists():
            try:
                os.kill(int(pid_file.read_text()), signal.SIGTERM)
            except ProcessLookupError:
                pass
            pid_file.unlink()
        log(f"mock {args.kind}: stopped")
        return
    if pid_file.exists():
        try:
            os.kill(int(pid_file.read_text()), 0)
            log(f"mock {args.kind}: already running")
            return
        except ProcessLookupError:
            pid_file.unlink()
    port = MOCK_PORTS[args.kind]
    (RIG / "logs").mkdir(parents=True, exist_ok=True)
    out = open(RIG / "logs" / f"mock-{args.kind}.log", "a")
    if args.kind == "iptv":
        command = [sys.executable, str(ROOT / "scripts" / "iptv_test_source.py"), str(port)]
    else:
        command = [sys.executable, str(HERE / "home_mock.py"), "--port", str(port),
                   "--log", str(RIG / "logs" / f"mock-{args.kind}.jsonl")]
    if args.kind == "home":
        command.append("--home")
    process = subprocess.Popen(command, stdout=out, stderr=subprocess.STDOUT, start_new_session=True)
    pid_file.write_text(str(process.pid))
    time.sleep(3)
    log(f"mock {args.kind}: pid {process.pid} on :{port}/:{port + 1}")


# -- UI driver ------------------------------------------------------------------------

DRIVER_BUILD = ROOT / "build" / "upgrade19" / "driver"


def driver_xctestrun(platform):
    sdk = SDK[platform]
    scheme = "Driver_tvOS" if platform == "tv" else "Driver_iOS"
    derived = DRIVER_BUILD / f"dd-{sdk}"
    found = sorted((derived / "Build" / "Products").glob(f"{scheme}_*.xctestrun"))
    if found:
        return found[-1]
    if DRIVER_BUILD.exists():
        shutil.rmtree(DRIVER_BUILD / "src", ignore_errors=True)
    shutil.copytree(HERE / "driver", DRIVER_BUILD / "src")
    run(["xcodegen", "generate"], cwd=DRIVER_BUILD / "src", timeout=300)
    destination = "generic/platform=tvOS Simulator" if platform == "tv" else "generic/platform=iOS Simulator"
    log(f"building UI driver {scheme}")
    run(["xcodebuild", "-project", "Upgrade19Driver.xcodeproj", "-scheme", scheme, "-destination", destination,
         "-derivedDataPath", derived, "build-for-testing"], cwd=DRIVER_BUILD / "src", timeout=1800)
    return sorted((derived / "Build" / "Products").glob(f"{scheme}_*.xctestrun"))[-1]


def driver_dir(name):
    return RIG / "driver" / name


def cmd_driver(args):
    state = load_state()
    entry = sim(state, args.sim)
    directory = driver_dir(args.sim)
    pid_file = directory / "xcodebuild.pid"
    if args.action == "stop":
        if (directory / "driver.ready").exists():
            try:
                ui(args.sim, "quit", _wait=20)
            except SystemExit:
                pass
        if pid_file.exists():
            try:
                os.killpg(int(pid_file.read_text()), signal.SIGTERM)
            except (ProcessLookupError, PermissionError):
                pass
        time.sleep(2)
        # The runner and its host must not ride along into a clone.
        apps = simctl("listapps", entry["udid"], check=False).stdout
        for bundle in sorted(set(re.findall(r'"(app\.dusk-player\.upgrade19\.[^"]+)"', apps))):
            simctl("uninstall", entry["udid"], bundle, check=False)
        shutil.rmtree(directory, ignore_errors=True)
        log(f"{args.sim}: driver stopped and uninstalled")
        return
    xctestrun = driver_xctestrun(entry["platform"])
    boot(entry["udid"], entry["platform"])
    shutil.rmtree(directory, ignore_errors=True)
    directory.mkdir(parents=True)
    out = open(directory / "xcodebuild.log", "w")
    env = dict(os.environ, TEST_RUNNER_UPGRADE19_DIR=str(directory))
    process = subprocess.Popen(["xcodebuild", "test-without-building", "-xctestrun", str(xctestrun),
                                "-destination", f"id={entry['udid']}", "-test-timeouts-enabled", "NO"],
                               stdout=out, stderr=subprocess.STDOUT, env=env, start_new_session=True)
    pid_file.write_text(str(process.pid))
    deadline = time.time() + 240
    while not (directory / "driver.ready").exists():
        if process.poll() is not None or time.time() > deadline:
            raise SystemExit(f"driver did not start: {directory / 'xcodebuild.log'}")
        time.sleep(1)
    log(f"{args.sim}: driver ready")


def ui(name, op, _wait=120, **params):
    directory = driver_dir(name)
    if not (directory / "driver.ready").exists():
        raise SystemExit(f"{name}: no driver (rig.py driver start {name})")
    counter = directory / "counter"
    number = int(counter.read_text()) + 1 if counter.exists() else 1
    counter.write_text(str(number))
    tmp = directory / f".cmd-{number}.json"
    tmp.write_text(json.dumps(dict(params, op=op)))
    tmp.rename(directory / f"cmd-{number}.json")
    result_file = directory / f"res-{number}.json"
    deadline = time.time() + _wait
    while not result_file.exists():
        if time.time() > deadline:
            raise SystemExit(f"{name}: driver timed out on {op} {params}")
        time.sleep(0.2)
    time.sleep(0.05)
    return json.loads(result_file.read_text())


def cmd_ui(args):
    params = json.loads(args.params) if args.params else {}
    result = ui(args.sim, args.op, **params)
    if args.op == "tree" and result.get("ok"):
        print(result["tree"])
    elif args.op == "elements" and result.get("ok"):
        for row in result["elements"]:
            extra = f" id={row['identifier']}" if row.get("identifier") else ""
            extra += f" value={row['value']!r}" if row.get("value") else ""
            extra += " FOCUSED" if row.get("focused") else ""
            print(f"{row['type']:3} {row['label']!r}{extra} {row['frame']}")
    else:
        print(json.dumps(result, indent=1))
    if not result.get("ok"):
        sys.exit(1)


# -- plex.tv sign-in ------------------------------------------------------------------

def link_code(elements):
    """The four-character plex.tv/link code: its own text on iOS, four tiles on tvOS."""
    texts = [e["label"] for e in elements if e["type"] == 48]  # staticText
    for text in texts:
        if re.fullmatch(r"[A-Z0-9]{4}", text):
            return text
    tiles = [t for t in texts if re.fullmatch(r"[A-Z0-9]", t)]
    return "".join(tiles[:4]) if len(tiles) >= 4 else None


def cmd_signin(args):
    """Starts 1.9's plex.tv sign-in on each simulator and prints the link codes.
    1.9 polls for about two minutes, then shows "Sign-in timed out"; run again
    for a fresh code."""
    state = load_state()
    codes = {}
    for name in args.sims:
        entry = sim(state, name)
        elements = ui(name, "elements")["elements"]
        labels = [e["label"] for e in elements]
        if entry["platform"] == "tv":
            if "New Code" in labels or any("Waiting for approval" in l for l in labels):
                pass
            else:
                ui(name, "remote", button="select")
                time.sleep(4)
        else:
            if not any("Waiting for approval" in l for l in labels):
                ui(name, "tap", label="Sign in with Plex", type="button")
                time.sleep(6)
            # SFSafariViewController covers the code (its controls are not in
            # Dusk's accessibility tree); polling runs on underneath.
        code = None
        for _ in range(10):
            code = link_code(ui(name, "elements")["elements"])
            if not code:
                # Behind the Safari sheet the snapshot walk sees nothing, but
                # the debug tree still lists the code's text.
                found = re.findall(r"StaticText, [^\n]*label: '([A-Z0-9]{4})'", ui(name, "tree").get("tree", ""))
                code = found[0] if found else None
            if code:
                break
            time.sleep(1)
        codes[name] = code
        (RIG / "signin").mkdir(parents=True, exist_ok=True)
        (RIG / "signin" / f"{name}.code").write_text(f"{code} {datetime.datetime.now().isoformat()}\n")
        if args.append and code:
            with open(args.append, "a") as handoff:
                handoff.write(f"{name} {code}\n")
            print(f"{name} {code}", flush=True)
    print("\nplex.tv/link codes (valid while 1.9 polls, about two minutes from now):")
    for name, code in codes.items():
        print(f"  {name:20} {code}")


# -- capture ----------------------------------------------------------------------------

def container(udid, kind="data"):
    result = simctl("get_app_container", udid, BUNDLE_ID, kind, check=False)
    return Path(result.stdout.strip()) if result.returncode == 0 else None


def group_containers(udid):
    result = simctl("get_app_container", udid, BUNDLE_ID, "groups", check=False)
    out = {}
    for line in result.stdout.splitlines():
        if "\t" in line:
            group, path = line.split("\t", 1)
            out[group.strip()] = Path(path.strip())
    return out


def typed(value):
    """Plist value → JSON with its type, so `true` and `1` stay apart."""
    if isinstance(value, bool):
        return {"bool": value}
    if isinstance(value, int):
        return {"int": value}
    if isinstance(value, float):
        return {"real": value}
    if isinstance(value, str):
        return {"string": value}
    if isinstance(value, bytes):
        digest = hashlib.sha256(value).hexdigest()
        try:
            return {"data": json.loads(value.decode("utf-8")), "encoding": "json", "sha256": digest}
        except (UnicodeDecodeError, json.JSONDecodeError):
            pass
        try:
            return {"data": typed(plistlib.loads(value)), "encoding": "plist", "sha256": digest}
        except Exception:
            return {"data": value.hex(), "encoding": "hex", "sha256": digest}
    if isinstance(value, datetime.datetime):
        return {"date": value.isoformat()}
    if isinstance(value, list):
        return {"array": [typed(v) for v in value]}
    if isinstance(value, dict):
        return {"dict": {k: typed(v) for k, v in sorted(value.items())}}
    return {"other": repr(value)}


def sha256(path):
    digest = hashlib.sha256()
    with open(path, "rb") as f:
        for block in iter(lambda: f.read(1 << 20), b""):
            digest.update(block)
    return digest.hexdigest()


def file_list(root):
    out = {}
    if not root or not root.exists():
        return out
    for path in sorted(root.rglob("*")):
        if path.is_symlink() or not path.is_file():
            continue
        rel = str(path.relative_to(root))
        if rel.startswith(("Library/Caches/", "tmp/", "Library/Saved Application State/")) \
                or "/com.apple." in "/" + rel or rel.startswith("Library/SplashBoard/"):
            continue
        stat = path.stat()
        row = {"size": stat.st_size}
        # Placeholder downloads are sparse and huge; hash only what is small.
        if stat.st_size <= 8 << 20:
            row["sha256"] = sha256(path)
        out[rel] = row
    return out


def keychain_dylib(platform):
    sdk = SDK[platform]
    out = RIG / "bin" / f"keychain_dump-{sdk}.dylib"
    source = HERE / "keychain_dump.m"
    if out.exists() and out.stat().st_mtime >= source.stat().st_mtime:
        return out
    out.parent.mkdir(parents=True, exist_ok=True)
    sdk_path = run(["xcrun", "--sdk", sdk, "--show-sdk-path"]).stdout.strip()
    target = "arm64-apple-tvos26.0-simulator" if sdk == "appletvsimulator" else "arm64-apple-ios26.0-simulator"
    run(["xcrun", "--sdk", sdk, "clang", "-dynamiclib", "-fobjc-arc", "-target", target, "-isysroot", sdk_path,
         "-framework", "Foundation", "-framework", "Security", "-o", out, source])
    return out


def keychain_inventory(udid, platform, dest):
    """Launches Dusk with keychain_dump.dylib: it lists Dusk's Keychain items
    (names, lengths, value hashes) and exits before any app code runs."""
    simctl("terminate", udid, BUNDLE_ID, check=False)
    if dest.exists():
        dest.unlink()
    env = dict(os.environ, SIMCTL_CHILD_DYLD_INSERT_LIBRARIES=str(keychain_dylib(platform)),
               SIMCTL_CHILD_UPGRADE19_KEYCHAIN_DUMP=str(dest))
    run(["xcrun", "simctl", "launch", udid, BUNDLE_ID], env=env, timeout=120)
    deadline = time.time() + 30
    while not dest.exists() and time.time() < deadline:
        time.sleep(0.5)
    simctl("terminate", udid, BUNDLE_ID, check=False)
    if not dest.exists():
        raise SystemExit("keychain inventory: no output (did the dylib load?)")
    return json.loads(dest.read_text())


def keychain_copy_step(udid, platform, account, direction, path, status):
    """One launch of Dusk with the library in copy mode; returns the OSStatus."""
    simctl("terminate", udid, BUNDLE_ID, check=False)
    if status.exists():
        status.unlink()
    env = dict(os.environ, SIMCTL_CHILD_DYLD_INSERT_LIBRARIES=str(keychain_dylib(platform)),
               SIMCTL_CHILD_UPGRADE19_KEYCHAIN_ACCOUNT=account,
               SIMCTL_CHILD_UPGRADE19_KEYCHAIN_STATUS=str(status),
               **{f"SIMCTL_CHILD_UPGRADE19_KEYCHAIN_COPY_{direction}": str(path)})
    run(["xcrun", "simctl", "launch", udid, BUNDLE_ID], env=env, timeout=120)
    deadline = time.time() + 30
    while not status.exists() and time.time() < deadline:
        time.sleep(0.5)
    simctl("terminate", udid, BUNDLE_ID, check=False)
    return int(status.read_text()) if status.exists() else None


def cmd_copy_token(args):
    """Copies Dusk's Plex account token from one simulator's Keychain to
    another's, stored as 1.9 stores a completed sign-in. For when plex.tv/link
    cannot complete on a simulator. The value never leaves RIG/secret (0600)
    and is deleted at once; nothing prints it."""
    state = load_state()
    source, target = sim(state, args.source), sim(state, args.target)
    for entry in (source, target):
        boot(entry["udid"], entry["platform"])
    secret_dir = RIG / "secret"
    secret_dir.mkdir(mode=0o700, parents=True, exist_ok=True)
    secret, status = secret_dir / "token", secret_dir / "status"
    try:
        out = keychain_copy_step(source["udid"], source["platform"], args.account, "OUT", secret, status)
        if out != 0 or not secret.exists():
            raise SystemExit(f"{args.source}: no {args.account} in the Keychain (OSStatus {out})")
        result = keychain_copy_step(target["udid"], target["platform"], args.account, "IN", secret, status)
        if result != 0:
            raise SystemExit(f"{args.target}: storing {args.account} failed (OSStatus {result})")
    finally:
        for leftover in (secret, status):
            if leftover.exists():
                leftover.unlink()
    log(f"{args.target}: {args.account} copied from {args.source} (as 1.9 stores a sign-in)")


def capture(name, out, note=""):
    """Everything an upgrade could change, with Dusk terminated: the defaults
    domain (through cfprefsd, not the possibly stale plist), the container and
    App Group file lists, and the Keychain inventory."""
    state = load_state()
    entry = sim(state, name)
    udid = entry["udid"]
    boot(udid, entry["platform"])
    out.mkdir(parents=True, exist_ok=True)
    simctl("terminate", udid, BUNDLE_ID, check=False)
    time.sleep(1)
    data = container(udid)
    if data is None:
        raise SystemExit(f"{name}: Dusk is not installed")
    # Through cfprefsd inside the simulator (the domain named by its path in
    # the container), not the plist file, which can lag behind.
    plist = out / "defaults.plist"
    domain = str(data / "Library" / "Preferences" / BUNDLE_ID)
    exported = run(["xcrun", "simctl", "spawn", udid, "defaults", "export", domain, "-"], text=False)
    plist.write_bytes(exported.stdout)
    values = plistlib.loads(exported.stdout)
    (out / "defaults.json").write_text(json.dumps({k: typed(v) for k, v in sorted(values.items())},
                                                  indent=1, sort_keys=True) + "\n")
    (out / "files.json").write_text(json.dumps(file_list(data), indent=1, sort_keys=True) + "\n")
    groups = {g: file_list(p) for g, p in group_containers(udid).items()}
    (out / "group-files.json").write_text(json.dumps(groups, indent=1, sort_keys=True) + "\n")
    for rel in ("Library/Application Support/Dusk/Downloads/downloads.json",
                "Library/Application Support/Dusk/Downloads/playback-sync.json"):
        source = data / rel if data else None
        if source and source.exists():
            shutil.copy2(source, out / Path(rel).name)
    keychain_inventory(udid, entry["platform"], out / "keychain.json")
    installed = entry.get("installed")
    meta = {"sim": name, "udid": udid, "platform": entry["platform"], "installed": installed,
            "commit": state["builds"].get(installed, {}).get("commit"), "note": note,
            "captured": datetime.datetime.now().isoformat(timespec="seconds")}
    (out / "meta.json").write_text(json.dumps(meta, indent=1, sort_keys=True) + "\n")
    log(f"{name}: captured → {out}")


def cmd_capture(args):
    capture(args.sim, Path(args.out).expanduser(), args.note or "")


# -- screenshots -------------------------------------------------------------------------

SHOT_SCREENS = ["home", "downloads", "iptv", "settings", "server-priority"]


def labels(name):
    return [e["label"] for e in ui(name, "elements")["elements"]]


def ios_goto(name, label):
    """A tab, or the same entry under More when the tab bar has no room."""
    if ui(name, "tap", label=label, type="button", timeout=3).get("ok"):
        return True
    # iPad: the top tab bar pages its overflow behind "Next Page".
    for _ in range(2):
        if not ui(name, "tap", label="Next Page", type="button", timeout=1).get("ok"):
            break
        time.sleep(1)
        if ui(name, "tap", label=label, type="button", timeout=2).get("ok"):
            return True
    # More may still show a page pushed earlier: its tab pops to the list.
    for _ in range(3):
        if not ui(name, "tap", label="More", type="button", timeout=3).get("ok"):
            return False
        time.sleep(1.5)
        if ui(name, "tap", label=label, type="button", timeout=2).get("ok"):
            return True
    return False


# Dusk's tvOS tab order (library tabs vary in between; Search and Settings end it).
TV_TAB_ORDER = ["Home", "Movies", "TV Shows", "Videos", "Live TV", "Collections", "Playlists", "Photos",
                "Downloads", "Search", "Settings"]
TV_TABS = {"Home", "Movies", "TV Shows", "Live TV", "Playlists", "Search", "Settings", "Downloads", "Videos",
           "Photos", "Collections"}


def tv_focused(name):
    return ui(name, "focused")["focused"]


def tv_goto(name, label):
    """Up to the tab bar, then sideways until the tab with `label` has focus.
    Menu only inside a pushed page: at a tab root it would leave Dusk.
    Offline, tvOS has no Downloads to fall back on and shows "Couldn't Load
    Plex" without tabs; Menu there would leave Dusk too, so give up."""
    if any("Couldn’t Load" in l or "Couldn't Load" in l for l in labels(name)):
        return False
    for attempt in range(4):
        ui(name, "remote", buttons=["up"] * 5, gap=0.35)
        focused = tv_focused(name)
        if focused.get("label") in TV_TABS and focused["frame"][1] < 160:
            break
        ui(name, "remote", button="menu", gap=1.5)
    # Step towards the tab from where focus is; the bar may scroll, so look
    # again after every step.
    stepped = False
    for _ in range(12):
        focused = tv_focused(name)
        if focused.get("label") == label:
            time.sleep(2)
            return True
        # Home hands focus straight to its hero and the tab bar hides, so
        # leaving the bar on the way to Home (the first tab) means Home is up.
        if label == "Home" and stepped and focused.get("label") not in TV_TABS:
            time.sleep(2)
            return True
        here = focused.get("label")
        if here in TV_TAB_ORDER and label in TV_TAB_ORDER:
            direction = "right" if TV_TAB_ORDER.index(label) > TV_TAB_ORDER.index(here) else "left"
        else:
            tabs = [e for e in ui(name, "elements")["elements"]
                    if e["type"] == 9 and e["label"] == label and e["frame"][1] < 160]
            direction = "right" if tabs and tabs[0]["frame"][0] > focused.get("frame", [0])[0] else "left"
        ui(name, "remote", button=direction, gap=0.7)
        stepped = True
    return False


def tv_focus_row(name, prefix, enter_first=False, steps=30):
    """Moves focus down (then up) to the row whose label starts with
    `prefix` and selects it. `enter_first` selects the focused row first."""
    if enter_first:
        ui(name, "remote", button="select", gap=2.0)
    for direction in ("down", "up"):
        for _ in range(steps):
            label = ui(name, "focused")["focused"].get("label") or ""
            if label.startswith(prefix):
                ui(name, "remote", button="select", gap=2.0)
                return True
            ui(name, "remote", button=direction, gap=0.35)
    return False


def take_shots(name, out, screens=SHOT_SCREENS):
    entry = sim(load_state(), name)
    tv = entry["platform"] == "tv"
    goto = tv_goto if tv else ios_goto
    out.mkdir(parents=True, exist_ok=True)
    taken = {}

    def shot(screen):
        path = out / f"{screen}.png"
        simctl("io", entry["udid"], "screenshot", "--type=png", str(path), timeout=60)
        taken[screen] = str(path)

    for screen in screens:
        if screen == "downloads" and tv:
            continue  # tvOS has no downloads
        if screen == "home":
            ok = goto(name, "Home")
        elif screen == "downloads":
            ok = not tv and goto(name, "Downloads")
        elif screen == "iptv":
            ok = goto(name, "Live TV")
        elif screen == "settings":
            ok = goto(name, "Settings")
            if ok and not tv:
                for _ in range(4):
                    ui(name, "swipe", dir="down")
        elif screen == "server-priority":
            ok = goto(name, "Settings")
            if ok and tv:
                # Settings › Libraries › Server Priority, by focus.
                ui(name, "remote", button="down", gap=0.6)
                ok = tv_focus_row(name, "Libraries") and tv_focus_row(name, "Server Priority")
            elif ok:
                # Settings › Libraries › Server Priority. The list keeps its
                # scroll position, so look upwards first.
                ok = False
                for direction in ["down"] * 4 + ["up"] * 8:
                    if ui(name, "tap", label="Libraries", type="button", timeout=1).get("ok"):
                        time.sleep(1.5)
                        ok = bool(ui(name, "tap", label="Server Priority", contains=True, timeout=3).get("ok"))
                        break
                    ui(name, "swipe", dir=direction)
        else:
            ok = False
        if ok:
            time.sleep(3)
            shot(screen)
        log(f"{name}: {screen} {'✓' if ok else 'not reachable'}")
    (out / "shots.json").write_text(json.dumps(taken, indent=1, sort_keys=True) + "\n")
    return taken


def pick_member(name, member, pin=None, remember=None):
    """Chooses `member` on the "Who's Watching?" picker, opening it from
    Settings › Switch User when it is not already up. `remember` sets the
    picker's Remember This User toggle (None leaves it)."""
    entry = sim(load_state(), name)
    tv = entry["platform"] == "tv"
    if not any("Watching" in l for l in labels(name)):
        if tv:
            tv_goto(name, "Settings")
            ui(name, "remote", button="down", gap=0.6)
            tv_focus_row(name, "Switch User")
        else:
            ios_goto(name, "Settings")
            for _ in range(4):
                ui(name, "swipe", dir="down")
            ui(name, "tap", label="Switch User", type="button", timeout=5)
            time.sleep(2)
    if not any("Watching" in l for l in labels(name)):
        raise SystemExit(f"{name}: no profile picker")
    if remember is not None:
        toggle = next((e for e in ui(name, "elements")["elements"]
                       if e["type"] == 40 and e["label"].startswith("Remember")), None)
        if toggle and (toggle.get("value") == "1") != remember:
            if tv:
                for _ in range(4):
                    if (ui(name, "focused")["focused"].get("label") or "").startswith("Remember"):
                        break
                    ui(name, "remote", button="down", gap=0.5)
                ui(name, "remote", buttons=["select", "up"], gap=0.8)
            else:
                ui(name, "tap", label=toggle["label"], type="switch")
    if tv:
        for direction in ("left", "right"):
            for _ in range(6):
                if ui(name, "focused")["focused"].get("label") == member:
                    break
                ui(name, "remote", button=direction, gap=0.5)
        ui(name, "remote", button="select", gap=2.0)
    else:
        ui(name, "tap", label=member, type="button")
        time.sleep(2)
    if pin and tv:
        # tvOS 1.9: a 3×4 keypad, focus starting on 1; four digits submit.
        keypad = {"1": (0, 0), "2": (0, 1), "3": (0, 2), "4": (1, 0), "5": (1, 1), "6": (1, 2),
                  "7": (2, 0), "8": (2, 1), "9": (2, 2), "0": (3, 1)}
        row, col = 0, 0
        time.sleep(1.5)
        for digit in pin:
            target_row, target_col = keypad[digit]
            moves = (["down"] * (target_row - row) + ["up"] * (row - target_row)
                     + ["right"] * (target_col - col) + ["left"] * (col - target_col))
            # Column moves first on the 0 row: it has no left neighbour.
            if target_row == 3 or row == 3:
                moves = sorted(moves, key=lambda m: m in ("up", "down"), reverse=row == 3)
            if moves:
                ui(name, "remote", buttons=moves, gap=0.4)
            ui(name, "remote", button="select", gap=0.6)
            row, col = target_row, target_col
        time.sleep(4)
        if any(l == "Enter PIN" for l in labels(name)):
            raise SystemExit(f"{name}: PIN refused")
    elif pin:
        # The PIN field has keyboard focus and no label (placeholder "PIN").
        result = ui(name, "type", text=pin)
        if not result.get("ok"):
            raise SystemExit(f"{name}: PIN entry failed: {result.get('error')}")
        time.sleep(0.5)
        if not ui(name, "tap", label="Continue", type="button", timeout=3).get("ok"):
            raise SystemExit(f"{name}: no Continue after the PIN")
        time.sleep(3)
        if any(l == "Enter PIN" for l in labels(name)):
            raise SystemExit(f"{name}: PIN refused")
    log(f"{name}: picked {member}")


def cmd_pick(args):
    pick_member(args.sim, args.member, args.pin, {"on": True, "off": False}.get(args.remember))


def compare_shots(before, after):
    """Share of pixels differing by more than 4 % per screen, plus a
    side-by-side image per screen in after/compare/ (ImageMagick)."""
    rows = {}
    shots_file = before / "shots.json"
    if not shots_file.exists() or not shutil.which("magick"):
        return rows
    (after / "compare").mkdir(exist_ok=True)
    for screen in json.loads(shots_file.read_text()):
        b, a = before / f"{screen}.png", after / f"{screen}.png"
        if not a.exists():
            rows[screen] = "no after screenshot"
            continue
        result = subprocess.run(["magick", "compare", "-metric", "AE", "-fuzz", "4%", str(b), str(a), "null:"],
                                capture_output=True, text=True)
        match = re.search(r"\(([\d.e-]+)\)", result.stderr)
        rows[screen] = f"{float(match.group(1)) * 100:.2f} % of pixels differ" if match else result.stderr.strip()
        subprocess.run(["magick", str(b), str(a), "+append", "-resize", "1400x",
                        str(after / "compare" / f"{screen}.png")], capture_output=True)
    return rows


def cmd_shots(args):
    take_shots(args.sim, Path(args.out).expanduser(), args.screens or SHOT_SCREENS)


# -- rig-written defaults ---------------------------------------------------------------

# Five settings a user may have changed (UserPreferences keys, 1.9 types).
CHANGED_SETTINGS = [
    ("continuousPlayEnabled", "-bool", "NO"),
    ("autoSkipCredits", "-bool", "YES"),
    ("blursUnwatchedEpisodes", "-bool", "YES"),
    ("upNextDuringCreditsEnabled", "-bool", "NO"),
    ("defaultSubtitleLanguage", "-string", "de"),
]
TRACK_FIXTURE = ROOT / "DuskTests" / "Fixtures" / "LegacyContainer" / "LegacyContainer-ShowTrackPreferences-track.json"


def track_key(profile, server, show):
    # ShowTrackPreferenceStore.Scope.storageKey (1.9 and main).
    return "ShowTrackPreferences.v1." + "".join(f"{len(c.encode())}:{c}" for c in (profile, server, show))


def cmd_seed_defaults(args):
    """Writes what 1.9 only produces through playback (a remembered per-show
    audio/subtitle track, which also writes the stream selection to the
    server) and the five changed settings, with Dusk terminated. The track
    value is the G4 fixture's bytes, which 1.9's ShowTrackPreferenceStore
    wrote; only the key is built here."""
    state = load_state()
    entry = sim(state, args.sim)
    udid = entry["udid"]
    simctl("terminate", udid, BUNDLE_ID, check=False)
    data = container(udid) or sys.exit("Dusk is not installed")
    domain = str(data / "Library" / "Preferences" / BUNDLE_ID)
    writes = [] if args.no_settings else list(CHANGED_SETTINGS)
    if args.profile and args.server and args.show:
        writes.append((track_key(args.profile, args.server, args.show), "-data", TRACK_FIXTURE.read_bytes().hex()))
    for key, kind, value in writes:
        run(["xcrun", "simctl", "spawn", udid, "defaults", "write", domain, key, kind, value])
        log(f"{args.sim}: {key} {kind} {value if kind != '-data' else '<G4 track preference>'}")


# -- mock Home variants ---------------------------------------------------------------------

MOCK_SERVER = "bigplexserver000000000000000000000000001"
MOCK_SHOW = "1301"
# Per member: the downloads 1.9 seeds (iOS only) and the IPTV source name.
MOCK_SEEDS = {
    "Rig Cee": ("rigcee", "movie:1004,season:750001", "Rig IPTV Cee"),
    "Rig Bee": ("rigbee", "movie:1006", "Rig IPTV Bee"),
}
MOCK_PINS = {"Rig Bee": "1234"}


def launch(name, mock=None, offline=False, extra=()):
    cmd_launch(argparse.Namespace(sim=name, mock=mock, offline=offline, extra=list(extra)))


def picker_up(name):
    return any("Watching" in l for l in labels(name))


def seed_member(name, member, remember):
    """Downloads (iOS) and an IPTV source through 1.9's screenshot-mode seeds,
    a playlist pinned through the UI (iOS), while `member` is active."""
    entry = sim(load_state(), name)
    tv = entry["platform"] == "tv"
    scope, downloads, iptv = MOCK_SEEDS[member]
    extra = ["-DuskScreenshotIPTVPlaylist", IPTV_PLAYLIST, "-DuskScreenshotIPTVGuide", IPTV_GUIDE,
             "-DuskScreenshotIPTVName", iptv, "-DuskScreenshotIPTVHeaderValue", "Bearer dusk-test-token"]
    if not tv:
        extra += ["-DuskScreenshotScreen", "downloads", "-DuskScreenshotSeedDownloads", downloads]
    launch(name, "home", extra=extra)
    time.sleep(10)
    if picker_up(name):
        # Remember off: 1.9 asks at every launch.
        pick_member(name, member, MOCK_PINS.get(member), remember)
    time.sleep(20)
    if not tv:
        launch(name, "home")
        time.sleep(10)
        if picker_up(name):
            pick_member(name, member, MOCK_PINS.get(member), remember)
            time.sleep(6)
        ios_goto(name, "Playlists")
        time.sleep(2)
        ui(name, "tap", label="Weekend Marathon", type="button", contains=True)
        time.sleep(2.5)
        # The playlist's own More (next to Shuffle), not the More tab.
        rows = ui(name, "elements")["elements"]
        shuffle = next(e for e in rows if e["type"] == 9 and e.get("identifier") == "shuffle")
        more = min((e for e in rows if e["type"] == 9 and e["label"] == "More"),
                   key=lambda e: abs(e["frame"][1] - shuffle["frame"][1]))
        x, y, w, h = more["frame"]
        ui(name, "tappoint", x=x + w / 2, y=y + h / 2)
        time.sleep(1.5)
        ui(name, "tap", label="Pin to Home", type="button")
        time.sleep(1.5)
    else:
        # tvOS pins through a long-press context menu the driver cannot
        # reach; these are the bytes 1.9 wrote for the same pin on iPhone.
        simctl("terminate", entry["udid"], BUNDLE_ID, check=False)
        domain = str(container(entry["udid"]) / "Library" / "Preferences" / BUNDLE_ID)
        pin = ('[{"title":"Weekend Marathon","id":{"ratingKey":"850001","serverID":"%s"}}]' % MOCK_SERVER).encode()
        run(["xcrun", "simctl", "spawn", entry["udid"], "defaults", "write", domain,
             f"PinnedHomePlaylists.v1.{scope}", "-data", pin.hex()])
    log(f"{name}: seeded {member} ({scope})")


def cmd_seed_mock(args):
    """Produces variant b, c or e on a fresh simulator with 1.9 installed and
    the driver running, against `mock start home` and `mock start iptv`."""
    name, variant = args.sim, args.variant
    launch(name, "home")
    time.sleep(12)
    if variant == "b":
        pick_member(name, "Rig Cee", remember=True)
        seed_member(name, "Rig Cee", True)
        final = "Rig Cee"
    elif variant == "c":
        pick_member(name, "Rig Cee", remember=False)
        seed_member(name, "Rig Cee", False)
        final = "Rig Cee"
    elif variant == "e":
        pick_member(name, "Rig Bee", MOCK_PINS["Rig Bee"], remember=True)
        seed_member(name, "Rig Bee", True)
        # seed_member leaves Dusk terminated on tvOS: start it on Bee again.
        launch(name, "home")
        time.sleep(15)
        pick_member(name, "Rig Cee", remember=True)
        time.sleep(8)
        seed_member(name, "Rig Cee", True)
        final = "Rig Cee"
    else:
        raise SystemExit("variants b, c, e only")
    scope = MOCK_SEEDS[final][0]
    simctl("terminate", sim(load_state(), name)["udid"], BUNDLE_ID, check=False)
    cmd_seed_defaults(argparse.Namespace(sim=name, profile=scope, server=MOCK_SERVER, show=MOCK_SHOW,
                                         no_settings=False))
    log(f"{name}: variant {variant} seeded; {final} active at the update")


def cmd_finish(args):
    """The kept 1.9 state's "before": launch, pick a member if asked (the
    picker screenshot is kept), screenshots, stop and uninstall the driver,
    capture, remember the capture as the simulator's "before"."""
    name = args.sim
    before = QA / args.variant / sim(load_state(), name)["platform"] / "before"
    launch(name, args.mock, args.offline)
    time.sleep(15)
    before.mkdir(parents=True, exist_ok=True)
    if args.pick:
        simctl("io", sim(load_state(), name)["udid"], "screenshot", "--type=png", str(before / "launch.png"))
        pick_member(name, args.pick, args.pin)
        time.sleep(8)
    take_shots(name, before)
    cmd_driver(argparse.Namespace(action="stop", sim=name))
    capture(name, before, note=args.note or "")
    cmd_mark(argparse.Namespace(sim=name, before=str(before)))
    cmd_sim(argparse.Namespace(action="note", name=name, note=f"variant {args.variant}: {args.note or ''}",
                               target=None, platform=None))


# -- diff ---------------------------------------------------------------------------------

# Values any launch rewrites (StoreKit poll time, usage counters, URL cache).
# They are listed apart, never hidden.
VOLATILE_DEFAULTS = {"SKTransactionUpdatesLastChecked", "lastUsageDay", "usageDayCount",
                     "supporterLastPromptUsageDayCount"}
VOLATILE_FILES = re.compile(r"^Library/(HTTPStorages|Preferences)/|^\.com\.apple\.")
VOLATILE_FIELDS = re.compile(r"/(updatedAt|refreshedAt)$")
JSON_FILES = ("downloads.json", "playback-sync.json")


def json_changes(x, y, path=""):
    """Field-level differences between two parsed JSON values."""
    if type(x) is not type(y):
        return [f"{path}: {short(x)} → {short(y)}"]
    if isinstance(x, dict):
        out = []
        for key in sorted(set(x) | set(y)):
            if key not in x:
                out.append(f"{path}/{key}: added {short(y[key])}")
            elif key not in y:
                out.append(f"{path}/{key}: removed (was {short(x[key])})")
            else:
                out += json_changes(x[key], y[key], f"{path}/{key}")
        return out
    if isinstance(x, list):
        out = [] if len(x) == len(y) else [f"{path}: {len(x)} → {len(y)} entries"]
        for i, (u, v) in enumerate(zip(x, y)):
            out += json_changes(u, v, f"{path}[{i}]")
        return out
    return [] if x == y else [f"{path}: {short(x)} → {short(y)}"]


def short(value):
    text = json.dumps(value, sort_keys=True)
    return text if len(text) <= 60 else text[:57] + "…"


def diff_captures(before, after):
    """added / removed / changed per store. `changed` carries the field-level
    detail; `reencoded` are Data values or files whose bytes changed while
    their parsed content did not; `volatile` are values every launch rewrites."""
    def load(directory, name, default):
        path = directory / name
        return json.loads(path.read_text()) if path.exists() else default

    def without_hash(value):
        return {k: v for k, v in value.items() if k != "sha256"} if isinstance(value, dict) else value

    report = {}
    b, a = load(before, "defaults.json", {}), load(after, "defaults.json", {})
    section = {"added": sorted(set(a) - set(b)), "removed": sorted(set(b) - set(a)),
               "changed": {}, "reencoded": [], "volatile": []}
    for key in sorted(set(a) & set(b)):
        if a[key] == b[key]:
            continue
        if key in VOLATILE_DEFAULTS:
            section["volatile"].append(key)
        elif without_hash(a[key]) == without_hash(b[key]):
            section["reencoded"].append(key)
        else:
            changes = json_changes(without_hash(b[key]), without_hash(a[key]))
            if all(VOLATILE_FIELDS.search(c.split(":")[0]) for c in changes):
                section["volatile"].append(key)
            else:
                section["changed"][key] = changes
    report["defaults"] = section

    bk = {(i["service"], i["account"]): i for i in load(before, "keychain.json", {}).get("items", [])}
    ak = {(i["service"], i["account"]): i for i in load(after, "keychain.json", {}).get("items", [])}
    report["keychain"] = {"added": sorted("/".join(k) for k in set(ak) - set(bk)),
                          "removed": sorted("/".join(k) for k in set(bk) - set(ak)),
                          "changed": {"/".join(k): ["value changed"] for k in sorted(set(ak) & set(bk))
                                      if ak[k]["sha256"] != bk[k]["sha256"]},
                          "reencoded": [], "volatile": []}

    bf, af = load(before, "files.json", {}), load(after, "files.json", {})
    section = {"added": sorted(set(af) - set(bf)), "removed": sorted(set(bf) - set(af)),
               "changed": {}, "reencoded": [], "volatile": []}
    for rel in sorted(set(af) & set(bf)):
        if af[rel] == bf[rel]:
            continue
        name = Path(rel).name
        if VOLATILE_FILES.search(rel):
            section["volatile"].append(rel)
        elif name in JSON_FILES and (before / name).exists() and (after / name).exists():
            changes = json_changes(load(before, name, None), load(after, name, None))
            significant = [c for c in changes if not VOLATILE_FIELDS.search(c.split(":")[0])]
            if not changes:
                section["reencoded"].append(rel)
            else:
                section["changed"][rel] = significant + (
                    [f"({len(changes) - len(significant)} volatile updatedAt changes)"]
                    if len(significant) < len(changes) else [])
        else:
            section["changed"][rel] = [f"size {bf[rel]['size']} → {af[rel]['size']}"]
    report["files"] = section
    return report


def report_markdown(report, title, before_meta, after_meta):
    lines = [f"# {title}", "",
             f"- before: {before_meta.get('installed')} `{(before_meta.get('commit') or '')[:8]}` "
             f"({before_meta.get('captured')})",
             f"- after: {after_meta.get('installed')} `{(after_meta.get('commit') or '')[:8]}` "
             f"({after_meta.get('captured')})",
             f"- launch: `{after_meta.get('note', '')}`", ""]
    for name in ("defaults", "keychain", "files"):
        section = report[name]
        lines.append(f"## {name}")
        for kind in ("added", "removed", "reencoded", "volatile"):
            items = section[kind]
            lines.append(f"- {kind} ({len(items)}): " + (", ".join(f"`{i}`" for i in items) if items else "none"))
        changed = section["changed"]
        lines.append(f"- changed ({len(changed)})" + (":" if changed else ": none"))
        for key, details in changed.items():
            lines.append(f"  - `{key}`")
            # Repeated record fields collapse to one line with a count.
            folded = {}
            for detail in details:
                folded.setdefault(re.sub(r"\[\d+\]", "[*]", detail), 0)
                folded[re.sub(r"\[\d+\]", "[*]", detail)] += 1
            for detail, count in folded.items():
                lines.append(f"    - {detail}" + (f" (×{count})" if count > 1 else ""))
        lines.append("")
    return "\n".join(lines)


def cmd_diff(args):
    before, after = Path(args.before).expanduser(), Path(args.after).expanduser()
    report = diff_captures(before, after)
    meta = lambda d: json.loads((d / "meta.json").read_text()) if (d / "meta.json").exists() else {}
    print(report_markdown(report, f"{before.name} → {after.name}", meta(before), meta(after)))


# -- upgrade -------------------------------------------------------------------------------

def cmd_upgrade(args):
    """Clones a kept 1.9 clone into a disposable simulator, installs `label`
    over it, launches it as the variant asks, captures "after", diffs against
    the clone's "before", and deletes the disposable unless --keep."""
    state = load_state()
    source = sim(state, args.sim)
    run_name = f"run-{args.sim}-{datetime.datetime.now():%m%d%H%M%S}"
    simctl("shutdown", source["udid"], check=False, timeout=180)
    udid = simctl("clone", source["udid"], SIM_PREFIX + run_name, timeout=900).stdout.strip()
    state["sims"][run_name] = {"udid": udid, "platform": source["platform"], "from": args.sim,
                               "installed": source.get("installed"), "note": "disposable"}
    save_state(state)
    out = QA / args.variant / source["platform"] / f"after-{args.label}-{datetime.datetime.now():%Y%m%d-%H%M}"
    try:
        boot(udid, source["platform"])
        simctl("install", udid, app_path(state, args.label, source["platform"]), timeout=600)
        state = load_state()
        state["sims"][run_name]["installed"] = args.label
        save_state(state)
        arguments = launch_arguments(source["platform"], args.mock, args.offline, args.extra)
        simctl("launch", udid, BUNDLE_ID, *arguments, timeout=120)
        log(f"{run_name}: {args.label} launched ({' '.join(arguments)}); waiting {args.wait}s")
        time.sleep(args.wait)
        out.mkdir(parents=True, exist_ok=True)
        simctl("io", udid, "screenshot", "--type=png", str(out / "launch.png"), timeout=60)
        notes = []
        if args.shots or args.pick:
            ui_args = argparse.Namespace(action="start", sim=run_name)
            cmd_driver(ui_args)
            ui(run_name, "activate")
            if args.pick:
                time.sleep(3)
                notes.append(f"profile picker at launch: {'yes' if picker_up(run_name) else 'no'}")
                pick_member(run_name, args.pick, args.pin)
                notes.append(f"then picked {args.pick}" + (" with its PIN" if args.pin else ""))
                time.sleep(8)
                simctl("io", udid, "screenshot", "--type=png", str(out / "picked.png"), timeout=60)
            if args.shots:
                take_shots(run_name, out)
            cmd_driver(argparse.Namespace(action="stop", sim=run_name))
        if args.hold:
            input(f"{run_name} is up ({udid}); drive it, then press Return to capture… ")
        capture(run_name, out, note=" ".join(arguments))
        before = Path(args.before).expanduser() if args.before else source_before(args.sim)
        if before:
            report = diff_captures(before, out)
            report["before"] = {"capture": str(before.relative_to(QA)) if QA in before.parents else before.name,
                                **{k: json.loads((before / "meta.json").read_text()).get(k)
                                   for k in ("installed", "commit", "captured", "note")}}
            report["observed"] = notes
            (out / "diff.json").write_text(json.dumps(report, indent=1, sort_keys=True) + "\n")
            meta = json.loads((before / "meta.json").read_text())
            text = report_markdown(report, f"{args.sim} → {args.label}", meta,
                                   json.loads((out / "meta.json").read_text()))
            if notes:
                text += "\n## observed\n" + "\n".join(f"- {n}" for n in notes) + "\n"
            shots = compare_shots(before, out)
            if shots:
                text += "\n## screenshots (before | after in compare/)\n" + "\n".join(
                    f"- {screen}: {verdict}" for screen, verdict in shots.items()) + "\n"
            (out / "diff.md").write_text(text + "\n")
            print(text)
    finally:
        if not args.keep:
            simctl("shutdown", udid, check=False, timeout=180)
            simctl("delete", udid, check=False, timeout=300)
            state = load_state()
            state["sims"].pop(run_name, None)
            save_state(state)
            log(f"{run_name}: deleted")
    log(f"after → {out}")


def source_before(name):
    entry = load_state()["sims"].get(name, {})
    path = entry.get("before")
    return Path(path) if path else None


def cmd_mark(args):
    state = load_state()
    sim(state, args.sim)["before"] = str(Path(args.before).expanduser())
    save_state(state)


# -- fixtures ------------------------------------------------------------------------------

FIXTURE_DIR = ROOT / "DuskTests" / "Fixtures" / "Upgrade19"
SECRET_KEYS = re.compile(r"(?i)token|password|secret|^pin$")
SKIP_DEFAULTS = {"SKTransactionUpdatesLastChecked"}


class Scrubber:
    """Real captures only. Identifiers are pseudonymised consistently (key
    names, values, nested JSON, file paths), so a scope string still matches
    across defaults, downloads.json and the file list; secrets and addresses
    are replaced outright."""

    def __init__(self, values):
        self.map = {}
        account = values.get("PlexPrimaryProfileID")
        if isinstance(account, str) and account:
            self.map[account] = "u19account"
        home = values.get("PlexActiveHomeUserData")
        try:
            user = json.loads(home) if isinstance(home, bytes) else {}
        except json.JSONDecodeError:
            user = {}
        self.user_ids = {user["id"]} if isinstance(user.get("id"), int) else set()
        if user.get("uuid") and user["uuid"] not in self.map:
            self.map[user["uuid"]] = "u19member"
        for name in ("username", "title", "friendlyName", "email"):
            if isinstance(user.get(name), str) and len(user[name]) > 2:
                self.map.setdefault(user[name], "u19user" if name != "email" else "u19@example.invalid")
        servers = []
        for key in values:
            m = re.match(r"PlexServerURL\.(.+)$|PlexLastGoodConnectionURI\.(.+)$", key)
            if m:
                servers.append(m.group(1) or m.group(2))
        priority = values.get("PlexServerPriority")
        try:
            for row in json.loads(priority) if isinstance(priority, bytes) else []:
                servers.append(row.get("machineIdentifier") or row.get("serverID") or "")
        except (json.JSONDecodeError, AttributeError):
            pass
        for index, server in enumerate(dict.fromkeys(x for x in servers if x), start=1):
            self.map[server] = f"u19server{index}"
        client = values.get("PlexClientIdentifier")
        if isinstance(client, str):
            self.map[client] = "U19-CLIENT-IDENTIFIER"
        # Server and owner names as the account shows them.
        snapshots = values.get("PlexServerSnapshots")
        try:
            rows = json.loads(snapshots) if isinstance(snapshots, bytes) else []
        except json.JSONDecodeError:
            rows = []
        for index, row in enumerate(rows if isinstance(rows, list) else [], start=1):
            for field, pseudonym in (("name", f"U19 Server {index}"), ("sourceTitle", "u19user")):
                if isinstance(row, dict) and isinstance(row.get(field), str) and len(row[field]) > 2:
                    self.map.setdefault(row[field], pseudonym)

    LOCAL_HOSTS = re.compile(r"(?i)^(127\.\d+\.\d+\.\d+|localhost|\[?::1\]?|.*\.invalid)$")

    def host(self, host):
        return host if self.LOCAL_HOSTS.match(host) else "u19-host.example.invalid"

    def text(self, value):
        # Hosts first: a server named like its host name must not turn the
        # host into a pseudonym with the domain left behind.
        value = re.sub(r"(?i)(\b[a-z][a-z0-9+.-]*://)([^/:\s\"'?#]+)",
                       lambda m: m.group(1) + self.host(m.group(2)), value)
        for original, pseudonym in sorted(self.map.items(), key=lambda kv: -len(kv[0])):
            value = value.replace(original, pseudonym)
        value = re.sub(r"(?i)(x-plex-token=)[^&\"'\s]+", r"\1<redacted>", value)
        value = re.sub(r"(?i)[a-z0-9-]+(\.[a-z0-9-]+)*\.plex\.direct", "u19-host.example.invalid", value)
        value = re.sub(r"(?<![\d.])(?!127\.)\d{1,3}\.\d{1,3}\.\d{1,3}\.\d{1,3}(?![\d.])", "203.0.113.19", value)
        value = re.sub(r"[A-Za-z0-9._%+-]+@(?!example\.invalid)[A-Za-z0-9.-]+\.[A-Za-z]{2,}", "u19@example.invalid", value)
        return value

    def value(self, value, key=""):
        if key == "id" and isinstance(value, int) and value in self.user_ids:
            return 19  # the account's Plex user id
        if isinstance(value, dict):
            return {self.text(k): self.value(v, k) for k, v in value.items()}
        if isinstance(value, list):
            return [self.value(v, key) for v in value]
        if isinstance(value, str):
            if SECRET_KEYS.search(key) and value:
                return "<redacted>"
            if key in ("address", "host") and not re.fullmatch(r"[\d.]+", value):
                return self.host(value)
            return self.text(value)
        return value


def fixture_value(value, scrubber):
    """A defaults value for the fixture: typed like `typed()`, Data as parsed
    JSON when it is JSON, else base64. Unscrubbed Data also keeps its exact
    bytes (base64), so a test can feed what 1.9 wrote."""
    import base64
    if isinstance(value, bytes):
        out = {}
        try:
            parsed = json.loads(value.decode("utf-8"))
            out = {"data": scrubber.value(parsed) if scrubber else parsed, "encoding": "json"}
        except (UnicodeDecodeError, json.JSONDecodeError):
            out = {"data": None, "encoding": "binary"}
        if out["data"] is None:
            # JSON values are compared parsed (as G4 does); only other Data
            # keeps its bytes, and only when nothing had to be scrubbed.
            out["base64"] = base64.b64encode(value).decode() if scrubber is None else "<withheld>"
        return out
    if isinstance(value, (list, dict)):
        if isinstance(value, dict):
            return {"dict": {(scrubber.text(k) if scrubber else k): fixture_value(v, scrubber)
                             for k, v in sorted(value.items())}}
        return {"array": [fixture_value(v, scrubber) for v in value]}
    if isinstance(value, str) and scrubber:
        return {"string": scrubber.text(value)}
    return typed(value)


def derived_scope(values):
    """1.9's `PlexService.activeProfileID` as it resolves from disk alone
    (offline, nothing fetched): active member, else the primary profile."""
    home = values.get("PlexActiveHomeUserData")
    if isinstance(home, bytes):
        user = json.loads(home)
        return user.get("uuid") or f"plex-home-{user.get('id')}"
    return values.get("PlexPrimaryProfileID")


def cmd_fixture(args):
    capture_dir = Path(args.capture).expanduser()
    meta = json.loads((capture_dir / "meta.json").read_text())
    values = plistlib.loads((capture_dir / "defaults.plist").read_bytes())
    scrubber = Scrubber(values) if args.provenance == "real" else None
    stem = f"Upgrade19-{args.variant}-{meta['platform']}"
    FIXTURE_DIR.mkdir(parents=True, exist_ok=True)
    written = []

    def write(suffix, obj=None, raw=None):
        path = FIXTURE_DIR / f"{stem}-{suffix}"
        if raw is not None:
            path.write_bytes(raw)
        else:
            path.write_text(json.dumps(obj, indent=1, sort_keys=True, ensure_ascii=False) + "\n")
        written.append(path)

    text = scrubber.text if scrubber else (lambda x: x)
    defaults = {text(k): fixture_value(v, scrubber) for k, v in sorted(values.items()) if k not in SKIP_DEFAULTS}
    write("defaults.json", defaults)
    keychain = json.loads((capture_dir / "keychain.json").read_text())["items"]
    write("keychain.json", [{"service": i["service"], "account": text(i["account"]), "length": i["length"]}
                            for i in keychain])
    files = json.loads((capture_dir / "files.json").read_text())
    write("files.json", {text(k): v["size"] for k, v in files.items()
                         if not VOLATILE_FILES.search(k) and not k.startswith("Library/HTTPStorages")})
    for name in JSON_FILES:
        source = capture_dir / name
        if source.exists():
            raw = source.read_bytes()
            if scrubber:
                raw = (json.dumps(scrubber.value(json.loads(raw)), sort_keys=True) + "\n").encode()
            write(name, raw=raw)
    scope = derived_scope(values)
    expect = {
        "variant": args.variant, "platform": meta["platform"], "provenance": args.provenance,
        "build": {"label": meta.get("installed"), "commit": meta.get("commit")},
        "captured": meta.get("captured"), "note": meta.get("note", ""),
        "scope": text(scope) if scope else None,
        "primaryProfileID": text(values.get("PlexPrimaryProfileID") or "") or None,
        "automaticSignIn": values.get("PlexAutomaticallySignInHomeUser", True),
        "homeMigrationCompleted": values.get("PlexHomeMigrationCompleted", False),
        "scopesWithData": sorted({text(m.group(1)) for k in values
                                  for m in [re.match(r"(?:IPTVSources|PinnedHomePlaylists\.v1)\.(.+)$", k)] if m}),
        "keychainAccounts": sorted(text(i["account"]) for i in keychain),
    }
    if args.reference:
        reference = Path(args.reference).expanduser()
        expect["reference"] = {"run": reference.name,
                               "diff": json.loads((reference / "diff.json").read_text())}
        expect["reference"] = json.loads(text(json.dumps(expect["reference"])))
    write("expect.json", expect)
    for path in written:
        log(f"fixture {path.relative_to(ROOT)}")
    check = subprocess.run([sys.executable, str(HERE / "check_fixtures.py"), *map(str, written)])
    if check.returncode:
        for path in written:
            path.unlink()
        raise SystemExit("check_fixtures.py refused the fixture; nothing kept")


# -- main ------------------------------------------------------------------------------

def main():
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = p.add_subparsers(dest="command", required=True)

    s = sub.add_parser("build", help="build a git ref for the iOS and tvOS simulators")
    s.add_argument("label")
    s.add_argument("--ref", required=True)
    s.set_defaults(func=cmd_build)

    s = sub.add_parser("sim", help="named simulators: ls | create NAME PLATFORM | boot | shutdown | clone NAME "
                                   "TARGET | rm | note")
    s.add_argument("action", choices=["ls", "create", "boot", "shutdown", "clone", "rm", "note"])
    s.add_argument("name", nargs="?")
    s.add_argument("target", nargs="?", help="create: iphone|ipad|tv; clone: the new name")
    s.add_argument("--note")
    s.set_defaults(func=lambda a: cmd_sim(argparse.Namespace(**{**vars(a), "platform": a.target})))

    s = sub.add_parser("install")
    s.add_argument("sim")
    s.add_argument("label")
    s.set_defaults(func=cmd_install)

    s = sub.add_parser("launch")
    s.add_argument("sim")
    s.add_argument("--mock", choices=sorted(MOCK_PORTS))
    s.add_argument("--offline", action="store_true")
    s.set_defaults(func=cmd_launch)

    s = sub.add_parser("terminate")
    s.add_argument("sim")
    s.set_defaults(func=cmd_terminate)

    s = sub.add_parser("shot")
    s.add_argument("sim")
    s.add_argument("png")
    s.set_defaults(func=cmd_shot)

    s = sub.add_parser("mock", help="start|stop the plex.tv/PMS mock (home: three-member Plex Home)")
    s.add_argument("action", choices=["start", "stop"])
    s.add_argument("kind", choices=sorted(MOCK_PORTS))
    s.set_defaults(func=cmd_mock)

    s = sub.add_parser("driver", help="start|stop the UI driver on a simulator")
    s.add_argument("action", choices=["start", "stop"])
    s.add_argument("sim")
    s.set_defaults(func=cmd_driver)

    s = sub.add_parser("ui", help="one driver command: ping, elements, tree, tap, tapxy, type, swipe, remote, "
                                  "wait, focused")
    s.add_argument("sim")
    s.add_argument("op")
    s.add_argument("params", nargs="?", help="JSON object, e.g. '{\"label\": \"Settings\"}'")
    s.set_defaults(func=cmd_ui)

    s = sub.add_parser("signin", help="start 1.9's plex.tv sign-in and print the link codes")
    s.add_argument("sims", nargs="+")
    s.add_argument("--append", help="also append '<sim> <CODE>' to this file as each code appears")
    s.set_defaults(func=cmd_signin)

    s = sub.add_parser("copy-token", help="copy Dusk's Plex token between simulators (when plex.tv/link cannot complete)")
    s.add_argument("source")
    s.add_argument("target")
    s.add_argument("--account", default="PlexAuthToken")
    s.set_defaults(func=cmd_copy_token)
    s = sub.add_parser("shots", help="screenshots of " + ", ".join(SHOT_SCREENS) + " (needs the driver)")
    s.add_argument("sim")
    s.add_argument("out")
    s.add_argument("--screens", nargs="*")
    s.set_defaults(func=cmd_shots)

    s = sub.add_parser("pick", help="choose a Plex Home member (picker or Settings › Switch User)")
    s.add_argument("sim")
    s.add_argument("member")
    s.add_argument("--pin")
    s.add_argument("--remember", choices=["on", "off"])
    s.set_defaults(func=cmd_pick)

    s = sub.add_parser("seed-mock", help="seed variant b, c or e against the Home mock")
    s.add_argument("sim")
    s.add_argument("variant", choices=["b", "c", "e"])
    s.set_defaults(func=cmd_seed_mock)

    s = sub.add_parser("finish", help="before-screenshots, capture and mark a kept 1.9 simulator")
    s.add_argument("sim")
    s.add_argument("--variant", required=True)
    s.add_argument("--mock", choices=sorted(MOCK_PORTS))
    s.add_argument("--offline", action="store_true")
    s.add_argument("--pick")
    s.add_argument("--pin")
    s.add_argument("--note")
    s.set_defaults(func=cmd_finish)

    s = sub.add_parser("fixture", help="write a capture as DuskTests/Fixtures/Upgrade19/Upgrade19-<variant>-<platform>-*")
    s.add_argument("capture")
    s.add_argument("--variant", required=True)
    s.add_argument("--provenance", required=True, choices=["real", "mock"],
                   help="real: a plex.tv sign-in (scrubbed, pseudonymised); mock: 1.9 against home_mock.py")
    s.add_argument("--reference", help="the main-over-1.9 run whose diff.json becomes the reference")
    s.set_defaults(func=cmd_fixture)

    s = sub.add_parser("seed-defaults", help="the five changed settings and a remembered show track")
    s.add_argument("sim")
    s.add_argument("--profile", help="profile scope string (e.g. the member's uuid)")
    s.add_argument("--server", help="server machine identifier")
    s.add_argument("--show", help="show rating key")
    s.add_argument("--no-settings", action="store_true")
    s.set_defaults(func=cmd_seed_defaults)

    s = sub.add_parser("capture")
    s.add_argument("sim")
    s.add_argument("out")
    s.add_argument("--note")
    s.set_defaults(func=cmd_capture)

    s = sub.add_parser("mark", help="remember a capture as the simulator's 'before'")
    s.add_argument("sim")
    s.add_argument("before")
    s.set_defaults(func=cmd_mark)

    s = sub.add_parser("diff")
    s.add_argument("before")
    s.add_argument("after")
    s.set_defaults(func=cmd_diff)

    s = sub.add_parser("upgrade", help="disposable clone + install LABEL + launch + capture + diff")
    s.add_argument("sim")
    s.add_argument("label")
    s.add_argument("--variant", required=True)
    s.add_argument("--mock", choices=sorted(MOCK_PORTS))
    s.add_argument("--offline", action="store_true")
    s.add_argument("--wait", type=int, default=25)
    s.add_argument("--before")
    s.add_argument("--keep", action="store_true", help="keep the disposable simulator")
    s.add_argument("--hold", action="store_true", help="pause before capturing, to drive the app")
    s.add_argument("--shots", action="store_true", help="take the 'after' screenshots (starts the driver)")
    s.add_argument("--pick", help="then choose this Home member (picker, or Settings › Switch User)")
    s.add_argument("--pin")
    s.set_defaults(func=cmd_upgrade)

    # Anything after `--` (launch, upgrade) is passed to Dusk as launch arguments.
    argv = sys.argv[1:]
    extra = argv[argv.index("--") + 1:] if "--" in argv else []
    args = p.parse_args(argv[:argv.index("--")] if "--" in argv else argv)
    args.extra = extra
    # A `timeout` or Ctrl-C still runs the `finally` blocks, so an upgrade
    # cut short deletes its disposable simulator.
    signal.signal(signal.SIGTERM, lambda *_: sys.exit(143))
    args.func(args)


if __name__ == "__main__":
    main()
