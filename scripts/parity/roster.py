#!/usr/bin/env python3
"""Mixed-roster rig (docs/accounts/equal-accounts-plan.md, EA-T1 and §8.4).

  roster.py run    [--rosters …] [--platforms …]   # sign in, relaunch, restore check, screens
  roster.py record [--rosters …] [--platforms …]   # the same, then store baseline-mixed/
  roster.py check  [--rosters …] [--platforms …]   # the same, then compare with baseline-mixed/
  roster.py repeat [--rosters …] [--platforms …]   # two runs compared with each other

For each platform (iPhone, iPad, Apple TV on the runtimes of
`baseline/manifest.json`) one disposable simulator is created and deleted at
the end. For each roster, on that simulator:

1. Its mocks start on fresh ports and stay up until the roster is done:
   `roster_mock.py` (plex.tv plus one PMS per Plex account; the second Plex
   account has a Plex Home with a PIN member) and one
   `scripts/jellyfin/mock_jellyfin.py serve` per Jellyfin account, each with
   its own server id and name.
2. The app is installed into an empty container and an empty Keychain
   (`simctl keychain reset`) and launched **without** `-DuskScreenshotMode`:
   `-DuskScreenshotPlexTV <mock> -DuskScreenshotAccounts <roster>`. The app
   signs in to every entry through its real flows, real stores and real
   Keychain (`ScreenshotMode.signInRoster`). Screenshot `signin`.
3. It is terminated and launched again with only `-DuskScreenshotPlexTV`:
   a real restore. The check: `DuskAccounts.v1`, `DuskProfiles.v1` and
   `JellyfinAccounts.v2` are byte-identical to step 2, no sign-in request
   (`POST /api/v2/pins`, `/Users/AuthenticateByName`) reached a mock, and
   every account's server answered at least one request. Screenshot `restore`.
4. Each manifest screen (`-DuskScreenshotScreen`, also a restore launch):
   screenshot and request list.

Output goes to --out (default ~/dusk-qa/equal-accounts/EA-T1/<time>):
`<platform>/<roster>/{signin,restore,<screen>}.png`, request lists,
`accounts-*.json` and `report.json`. Exit status 0 only when every restore
check passed (and, for check/repeat, nothing differs).

The mixed baseline (`baseline-mixed/`) is separate from the Plex-only one and
never replaces it. It holds, per platform and roster, each screen's reduced
screenshot and its set of distinct requests (counts are not compared: two
accounts load in parallel and their repeat counts race; image loads are
listed but not compared).
"""
import argparse
import contextlib
import datetime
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

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
import gate  # noqa: E402

ROOT = gate.ROOT
BUNDLE_ID = gate.BUNDLE_ID
MANIFEST = HERE / "baseline-mixed" / "manifest.json"
BASELINE = HERE / "baseline-mixed"
JELLYFIN_MOCK = ROOT / "scripts" / "jellyfin" / "mock_jellyfin.py"
SIGN_IN_REQUESTS = re.compile(r"^POST /api/v2/pins$|^POST /users/authenticatebyname", re.IGNORECASE)
STORE_KEYS = ("DuskAccounts.v1", "DuskProfiles.v1", "JellyfinAccounts.v2")
# Query fields that never select content (gate.STRIPPED_QUERY covers Plex).
# Image loads and single-item hydration follow Home underneath (its hero
# rotates outside screenshot mode) and whichever server's copy of a merged
# title wins; they stay in the lists but are not compared.
IMAGE_REQUEST = re.compile(r"/Images/|/photo/:/transcode|/library/metadata/\d+/(thumb|art)|/composite/"
                           r"|GET /library/metadata/\d+\?|GET /Items/[0-9a-f]{32}\?|GET /Users/[0-9a-f]{32}/Items/[0-9a-f]{32}"
                           # Home's recommendation genre probes (count-free in G2 as well).
                           r"|/library/sections/\w+/all\?.*genre="
                           # The photo library's first page (Photos joins once counted non-empty).
                           r"|GET /Items\?.*includeItemTypes=(Photo,Video|PhotoAlbum,Folder)&")
JELLYFIN_VOLATILE = {"api_key", "apikey", "deviceid", "playsessionid", "tag", "maxstartdate", "minstartdate",
                     "minenddate", "maxenddate", "nextupdatecutoff", "dateplayed", "_"}


def log(message):
    gate.log(message)


# -- mocks -------------------------------------------------------------------------

class Mocks:
    """Every mock a roster needs, on fresh ports, up for the whole roster."""

    def __init__(self, roster, out):
        self.roster, self.out = roster, out
        self.processes, self.logs, self.roles = [], [], {}
        self.plex_port = None
        self.entries = []          # launch-argument entries, roster order
        self.servers = []          # role of each account's server, roster order

    def __enter__(self):
        plex_count = self.roster.count("plex")
        self.plex_port = free_port_block(plex_count + 1)
        plex_log = self.out / "mock-plex.jsonl"
        command = [sys.executable, "-I", str(HERE / "roster_mock.py"), "--port", str(self.plex_port),
                   "--log", str(plex_log), "--plex", str(plex_count)]
        if plex_count > 1:
            command += ["--home", "1"]
        self.start(command, "plex", plex_log, "ready")
        plex_index = jellyfin_index = 0
        for kind in self.roster:
            if kind == "plex":
                # The second Plex account has the Plex Home: it is added on
                # its PIN member, as Add Server's one-time pick would.
                self.entries.append("plex=Rig Bee:1234" if plex_index == 1 else "plex")
                self.servers.append(f"pms{plex_index}")
                plex_index += 1
                continue
            port = free_port_block(1)
            name = f"jellyfin{jellyfin_index}"
            jellyfin_log = self.out / f"mock-{name}.jsonl"
            self.start([sys.executable, "-I", str(JELLYFIN_MOCK), "serve", "--port", str(port),
                        "--log", str(jellyfin_log), "--server-id", f"{jellyfin_index + 1:x}" * 32,
                        "--user-id", f"{jellyfin_index + 10:x}" * 32,
                        "--server-name", f"Roster Jellyfin {jellyfin_index + 1}"],
                       name, jellyfin_log, "mock_jellyfin serve")
            self.roles[jellyfin_log] = name
            self.entries.append(f"jellyfin=http://127.0.0.1:{port}")
            self.servers.append(name)
            jellyfin_index += 1
        return self

    def start(self, command, name, request_log, ready):
        request_log.unlink(missing_ok=True)
        request_log.touch()
        output = self.out / f"mock-{name}.out"
        handle = output.open("w")
        process = subprocess.Popen(command, stdout=handle, stderr=subprocess.STDOUT, start_new_session=True)
        self.processes.append((process, handle))
        self.logs.append(request_log)
        deadline = time.time() + 60
        while ready not in output.read_text():
            if process.poll() is not None or time.time() > deadline:
                raise RuntimeError(f"mock {name} did not start: {output}")
            time.sleep(0.2)

    def __exit__(self, *_):
        for process, handle in self.processes:
            with contextlib.suppress(ProcessLookupError):
                os.killpg(process.pid, signal.SIGTERM)
            with contextlib.suppress(subprocess.TimeoutExpired):
                process.wait(timeout=10)
            handle.close()

    def count(self):
        return sum(len(path.read_text().splitlines()) for path in self.logs)

    def mark(self):
        return {path: len(path.read_text().splitlines()) for path in self.logs}

    def requests_since(self, mark):
        """[{role, method, target, time}] of every mock since `mark`."""
        out = []
        for path in self.logs:
            for raw in path.read_text().splitlines()[mark.get(path, 0):]:
                if not raw.strip():
                    continue
                entry = json.loads(raw)
                role = entry.get("role") or self.roles.get(path, "?")
                out.append({"role": role, "method": entry["method"], "target": entry["target"],
                            "time": entry["time"]})
        return out


def free_port_block(size):
    """`size` consecutive free ports (gate.free_port_pair checks two)."""
    for _ in range(200):
        port = gate.free_port_pair()
        if size <= 2:
            return port
        with contextlib.ExitStack() as stack:
            try:
                for candidate in range(port, port + size):
                    s = stack.enter_context(gate.socket.socket())
                    s.bind(("127.0.0.1", candidate))
                return port
            except OSError:
                continue
    raise RuntimeError("no free port block")


# -- app state -----------------------------------------------------------------------

def stores(sim):
    """The roster's stored keys, read through cfprefsd (the plist can lag)."""
    data = gate.run(["xcrun", "simctl", "get_app_container", sim.udid, BUNDLE_ID, "data"]).stdout.strip()
    domain = str(Path(data) / "Library" / "Preferences" / BUNDLE_ID)
    exported = subprocess.run(["xcrun", "simctl", "spawn", sim.udid, "defaults", "export", domain, "-"],
                              capture_output=True, timeout=60)
    values = plistlib.loads(exported.stdout) if exported.returncode == 0 and exported.stdout else {}
    out = {}
    for key in STORE_KEYS:
        value = values.get(key)
        if isinstance(value, bytes):
            try:
                value = json.loads(value)
            except ValueError:
                value = value.hex()
        out[key] = value
    return out


def launch(sim, manifest, mocks, extra=()):
    arguments = ["-DuskScreenshotPlexTV", f"http://127.0.0.1:{mocks.plex_port}", "-DuskScreenshotMute", "1",
                 "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
    arguments += manifest.get("launch_arguments", {}).get(sim.platform, [])
    sim.simctl("terminate", BUNDLE_ID, check=False)
    sim.simctl("launch", BUNDLE_ID, *arguments, *extra, timeout=120)


def rig_log_time(sim):
    """Now, as `log show --start` takes it (a simulator runs on the Mac's clock)."""
    return datetime.datetime.now().strftime("%Y-%m-%d %H:%M:%S")


def routed(sim, since, screen, log_file, wait=20):
    """Whether the app logged `routed <screen>` since `since` (ScreenshotMode's RosterRig log)."""
    for _ in range(wait):
        shown = subprocess.run(["xcrun", "simctl", "spawn", sim.udid, "log", "show", "--start", since,
                                "--style", "compact", "--predicate",
                                'subsystem == "app.dusk" AND category == "RosterRig"'],
                               capture_output=True, text=True, timeout=60).stdout
        log_file.write_text(shown)
        if f"roster: routed {screen}" in shown:
            return True
        if "roster: never routed" in shown:
            log("    " + next(l for l in shown.splitlines() if "never routed" in l).split("roster: ", 1)[1])
            return False
        time.sleep(1)
    return False


def settle(mocks, timing):
    """At least `min_seconds`, then `quiet_seconds` without a request."""
    start = time.time()
    last_count, last_change = -1, start
    while True:
        count, now = mocks.count(), time.time()
        if count != last_count:
            last_count, last_change = count, now
        if now - start >= timing["min_seconds"] and now - last_change >= timing["quiet_seconds"]:
            break
        if now - start >= timing["max_seconds"]:
            log(f"    still requesting after {timing['max_seconds']} s")
            break
        time.sleep(0.25)
    time.sleep(timing["settle_seconds"])


def normalised(requests):
    """The set of distinct `[role] METHOD path?query` lines, sorted."""
    lines = set()
    for entry in requests:
        target = entry["target"]
        if "?" in target:
            path, query = target.split("?", 1)
            kept = [part for part in query.split("&")
                    if part.split("=", 1)[0].lower() not in JELLYFIN_VOLATILE]
            target = path + ("?" + "&".join(kept) if kept else "")
        line = f"[{entry['role']}] " + gate.normalise_target(entry["method"], target, entry["time"])
        lines.add(gate.UUID_LIKE.sub("<uuid>", line))
    return "".join(f"{line}\n" for line in sorted(lines))


# -- one roster ----------------------------------------------------------------------

def run_roster(sim, app, roster_name, manifest, out):
    roster = roster_name.split("+")
    timing = manifest["timing"]
    out.mkdir(parents=True, exist_ok=True)
    report = {"roster": roster_name, "platform": sim.platform, "problems": []}
    sim.simctl("terminate", BUNDLE_ID, check=False)
    sim.simctl("uninstall", BUNDLE_ID, check=False)
    # Keychain items can outlive an uninstall; a stray PlexAuthToken would
    # restore as [plex].
    gate.run(["xcrun", "simctl", "keychain", sim.udid, "reset"], check=False)
    sim.simctl("install", str(app), timeout=300)

    with Mocks(roster, out) as mocks:
        log(f"  {roster_name}: {', '.join(mocks.entries)} (plex.tv :{mocks.plex_port})")
        mark = mocks.mark()
        launch(sim, manifest, mocks, ["-DuskScreenshotAccounts", ",".join(mocks.entries)])
        settle(mocks, {**timing, "max_seconds": timing["max_seconds"] + 30})
        gate.stable_screenshot(sim, out / "signin.png", manifest, {"name": "signin"})
        signed_in = stores(sim)
        (out / "accounts-signin.json").write_text(json.dumps(signed_in, indent=1, sort_keys=True) + "\n")
        signin_requests = mocks.requests_since(mark)
        (out / "signin.requests.txt").write_text(normalised(signin_requests))
        accounts = (signed_in.get("DuskAccounts.v1") or [])
        kinds = [entry.get("kind") for entry in accounts] if isinstance(accounts, list) else []
        report["accounts"] = accounts
        if kinds != roster:
            report["problems"].append(f"signed in as {kinds}, expected {roster}")

        sim.simctl("terminate", BUNDLE_ID, check=False)
        time.sleep(1)
        mark = mocks.mark()
        launch(sim, manifest, mocks)
        settle(mocks, timing)
        gate.stable_screenshot(sim, out / "restore.png", manifest, {"name": "restore"})
        restored = stores(sim)
        (out / "accounts-restore.json").write_text(json.dumps(restored, indent=1, sort_keys=True) + "\n")
        restore_requests = mocks.requests_since(mark)
        (out / "restore.requests.txt").write_text(normalised(restore_requests))
        for key in STORE_KEYS:
            if restored.get(key) != signed_in.get(key):
                report["problems"].append(f"{key} changed on relaunch")
        signins = [r for r in restore_requests if SIGN_IN_REQUESTS.search(f"{r['method']} {r['target'].split('?')[0]}")]
        if signins:
            report["problems"].append(f"relaunch signed in again: {signins[0]['method']} {signins[0]['target']}")
        reached = {r["role"] for r in restore_requests}
        for role in mocks.servers:
            if role not in reached:
                report["problems"].append(f"relaunch never reached {role}")

        for screen in manifest["screens"]:
            mark = mocks.mark()
            started = rig_log_time(sim)
            launch(sim, manifest, mocks, ["-DuskScreenshotScreen", screen["screen"]])
            settle(mocks, timing)
            if not routed(sim, started, screen["screen"], out / f"{screen['name']}.rig.log"):
                report["problems"].append(f"{screen['name']}: never routed to {screen['screen']}")
            gate.stable_screenshot(sim, out / f"{screen['name']}.png", manifest, screen)
            (out / f"{screen['name']}.requests.txt").write_text(normalised(mocks.requests_since(mark)))
        sim.simctl("terminate", BUNDLE_ID, check=False)

    state = "ok" if not report["problems"] else "; ".join(report["problems"])
    log(f"  {roster_name}: restore {state}")
    (out / "report.json").write_text(json.dumps(report, indent=1, sort_keys=True) + "\n")
    return report


def run_platform(platform, manifest, out, rosters):
    app = gate.build_app(platform, out)
    spec = {**manifest["devices"][platform]}
    reports = []
    with gate.Simulator(platform, spec, out) as sim:
        for roster in rosters:
            reports.append(run_roster(sim, app, roster, manifest, out / platform / roster))
    return reports


# -- baseline ------------------------------------------------------------------------

def store_baseline(run_dir, manifest, platforms, rosters):
    for platform in platforms:
        factor = manifest["devices"][platform]["scale"]
        for roster in rosters:
            source, target = run_dir / platform / roster, BASELINE / platform / roster
            target.mkdir(parents=True, exist_ok=True)
            for screen in manifest["screens"]:
                name = screen["name"]
                shutil.copy(source / f"{name}.requests.txt", target / f"{name}.requests.txt")
                if screen.get("pixels") is False:
                    continue
                png = source / f"{name}.png"
                if gate.image_stddev(png) < 0.02:
                    raise RuntimeError(f"{platform}/{roster}/{name}: near-uniform screenshot, refusing it: {png}")
                gate.reduced(png, factor, target / f"{name}.png")
    # A partial re-record (--platforms/--rosters) keeps the rest of the record.
    previous = json.loads((BASELINE / "recorded.json").read_text()) if (BASELINE / "recorded.json").exists() else {}
    recorded = {**gate.environment(), "recorded": datetime.datetime.now().isoformat(timespec="seconds"),
                "platforms": sorted(set(previous.get("platforms", [])) | set(platforms)),
                "rosters": sorted(set(previous.get("rosters", [])) | set(rosters))}
    (BASELINE / "recorded.json").write_text(json.dumps(recorded, indent=1, sort_keys=True) + "\n")


def compare(expected_dir, actual_dir, manifest, platforms, rosters, diff_dir, expected_reduced):
    """Differences between two runs (or a run and the baseline), as lines."""
    problems = []
    for platform in platforms:
        factor = manifest["devices"][platform]["scale"]
        for roster in rosters:
            for screen in manifest["screens"]:
                name, where = screen["name"], f"{platform}/{roster}/{screen['name']}"
                expected = expected_dir / platform / roster / f"{name}.requests.txt"
                actual = actual_dir / platform / roster / f"{name}.requests.txt"
                if not expected.exists() or not actual.exists():
                    problems.append(f"{where}: missing request list")
                else:
                    before, after = ({l for l in path.read_text().splitlines() if not IMAGE_REQUEST.search(l)}
                                     for path in (expected, actual))
                    if before != after:
                        diff = diff_dir / platform / roster / f"{name}.requests.diff"
                        diff.parent.mkdir(parents=True, exist_ok=True)
                        diff.write_text("".join(f"- {l}\n" for l in sorted(before - after))
                                        + "".join(f"+ {l}\n" for l in sorted(after - before)))
                        problems.append(f"{where}: requests differ ({len(before - after)} gone, "
                                        f"{len(after - before)} new) → {diff}")
                if screen.get("pixels") is False:
                    continue
                expected_png = expected_dir / platform / roster / f"{name}.png"
                actual_png = actual_dir / platform / roster / f"{name}.png"
                if not expected_png.exists() or not actual_png.exists():
                    problems.append(f"{where}: missing screenshot")
                    continue
                target = diff_dir / platform / roster
                target.mkdir(parents=True, exist_ok=True)
                a = gate.reduced(actual_png, factor, target / f"{name}.actual.png")
                e = expected_png if expected_reduced else gate.reduced(expected_png, factor,
                                                                        target / f"{name}.expected.png")
                masked = [mask_copy(img, screen, platform) for img in (e, a)]
                share, text = gate.pixel_difference(masked[0], masked[1], target / f"{name}.diff.png",
                                                    manifest["tolerance"])
                if share > manifest["tolerance"]["max_differing_share"]:
                    problems.append(f"{where}: pixels differ, {text} → {target / (name + '.diff.png')}")
    return problems


def mask_copy(png, screen, platform):
    """A copy with the screen's masks (point coordinates, as in baseline/manifest.json) blacked out."""
    masks = screen.get("masks", {}).get(platform, [])
    if not masks:
        return png
    out = png.with_suffix(".masked.png")
    draw = []
    for x, y, w, h in masks:
        draw += ["-draw", f"rectangle {x},{y} {x + w},{y + h}"]
    gate.run(["magick", str(png), "-fill", "black", *draw, str(out)])
    return out


# -- main ----------------------------------------------------------------------------

def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("mode", choices=["run", "record", "check", "repeat"])
    parser.add_argument("--platforms", default="iphone,ipad,tv")
    parser.add_argument("--rosters", help="comma-separated, e.g. plex+jellyfin,jellyfin+jellyfin "
                                          "(default: the manifest's)")
    parser.add_argument("--out", type=Path)
    args = parser.parse_args()

    manifest = json.loads(MANIFEST.read_text())
    platforms = args.platforms.split(",")
    rosters = args.rosters.split(",") if args.rosters else manifest["rosters"]
    for roster in rosters:
        if not all(kind in ("plex", "jellyfin") for kind in roster.split("+")):
            parser.error(f"unknown roster {roster!r}: entries are plex or jellyfin, joined by +")
    stamp = datetime.datetime.now().strftime("%Y%m%d-%H%M%S")
    out = args.out or Path.home() / "dusk-qa" / "equal-accounts" / "EA-T1" / stamp
    out.mkdir(parents=True, exist_ok=True)
    log(f"roster rig {args.mode}: {', '.join(rosters)} on {', '.join(platforms)} → {out}")

    def terminate(_signal, _frame):
        raise KeyboardInterrupt
    signal.signal(signal.SIGTERM, terminate)

    runs = [out / "run1", out / "run2"] if args.mode == "repeat" else [out]
    failures = []
    for run_dir in runs:
        for platform in platforms:
            for report in run_platform(platform, manifest, run_dir, rosters):
                failures += [f"{platform}/{report['roster']}: {p}" for p in report["problems"]]

    if args.mode == "record" and not failures:
        store_baseline(out, manifest, platforms, rosters)
        log(f"baseline stored in {BASELINE}")
    elif args.mode == "check":
        failures += compare(BASELINE, out, manifest, platforms, rosters, out / "diff", expected_reduced=True)
    elif args.mode == "repeat":
        failures += compare(runs[0], runs[1], manifest, platforms, rosters, out / "diff", expected_reduced=False)

    (out / "summary.txt").write_text("".join(f"{f}\n" for f in failures) or "ok\n")
    for failure in failures:
        log(f"FAIL {failure}")
    log("roster rig: ok" if not failures else f"roster rig: {len(failures)} problem(s)")
    return 1 if failures else 0


if __name__ == "__main__":
    sys.exit(main())
