#!/usr/bin/env python3
"""Refuses fixture files that carry a credential or a real address.

Run before every commit that touches DuskTests/Fixtures/Upgrade19:

  scripts/upgrade19/check_fixtures.py [--captures DIR ...] [paths…]

Checks every file under the fixture directory (or the given paths) for:

  * a Plex token: a value under a key named like token / authToken /
    accessToken / X-Plex-Token that is not a known placeholder, and any
    20-character Plex-token-shaped string;
  * URL hosts and `address` / `host` values other than loopback, `.invalid`
    and the documentation ranges;
  * `plex.direct` hosts, IPv4 addresses other than loopback and the
    documentation ranges, e-mail addresses outside example.invalid;
  * the actual Keychain values of the rig's captures: every capture's
    keychain.json lists each item's length and SHA-256 (never the value), and
    every string of that length in a fixture is hashed and compared. The rig's
    capture directory (~/dusk-qa/equal-accounts/EA-T0) is searched by default.

Exit status 1 with one line per finding.
"""
import argparse
import hashlib
import json
import os
import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
FIXTURES = ROOT / "DuskTests" / "Fixtures" / "Upgrade19"
CAPTURES = Path(os.environ.get("DUSK_UPGRADE19_QA", Path.home() / "dusk-qa" / "equal-accounts" / "EA-T0"))

# Placeholders the rig and the mocks use on purpose.
ALLOWED_TOKENS = {
    "<redacted>", "dusk-screenshot-demo-token", "rig-member-token-bee", "rig-member-token-cee",
    "big-server-token", "Bearer dusk-test-token", "dusk-test-token",
}
TOKEN_KEY = re.compile(r"(?i)^(x-plex-token|token|authtoken|accesstoken|authenticationtoken|access_token|"
                       r"refresh_token|apikey|api_key|password|pin)$")
PLEX_TOKEN_SHAPE = re.compile(r"(?<![A-Za-z0-9_-])[A-Za-z0-9_-]{20}(?![A-Za-z0-9_-])")
QUERY_TOKEN = re.compile(r"(?i)x-plex-token=([^&\"'\s]+)")
PLEX_DIRECT = re.compile(r"(?i)[a-z0-9.-]*plex\.direct")
IPV4 = re.compile(r"(?<![\d.])(\d{1,3})\.(\d{1,3})\.(\d{1,3})\.(\d{1,3})(?![\d.])")
EMAIL = re.compile(r"[A-Za-z0-9._%+-]+@([A-Za-z0-9.-]+\.[A-Za-z]{2,})")
URL_HOST = re.compile(r"(?i)\b[a-z][a-z0-9+.-]*://([^/:\s\"'?#]+)")
LOCAL_HOST = re.compile(r"(?i)^(127\.\d+\.\d+\.\d+|localhost|\[?::1\]?|.*\.invalid|192\.0\.2\.\d+|198\.51\.100\.\d+|203\.0\.113\.\d+)$")
# Anything that reads as a domain name. File names (.json, .jpg …) are not.
DOMAIN = re.compile(r"(?i)\b(?:[a-z0-9-]+\.)+(?:bz|ch|com|net|org|io|de|tv|me|app|dev|cloud|co|uk|eu|xyz|lan|"
                    r"local|home|arpa|direct|link|info|biz|us|nl|fr|at|it)\b")
ALLOWED_DOMAIN = re.compile(r"(?i)(^|\.)(example\.(com|org|net)|plex\.tv|getdusk\.app|apple\.com|"
                            r"com\.dusk-player\.app|dusk-player\.app)$|^com\.apple\.")
# Hex ids (sha256 file names, machine identifiers) and UUID pieces are not tokens.
NOT_A_TOKEN = re.compile(r"^[0-9a-f]+$|^[0-9A-F]+$|^[0-9]+$")


def allowed_ip(parts):
    a, b, c, _ = (int(p) for p in parts)
    return a == 127 or (a, b, c) in {(192, 0, 2), (198, 51, 100), (203, 0, 113)} or a == 0


def keychain_hashes(capture_dirs):
    hashes = {}
    for directory in capture_dirs:
        for path in Path(directory).expanduser().rglob("keychain.json"):
            try:
                items = json.loads(path.read_text()).get("items", [])
            except (OSError, json.JSONDecodeError):
                continue
            for item in items:
                if item.get("length", 0) >= 8:
                    hashes.setdefault(item["length"], set()).add(item["sha256"])
    return hashes


def strings_in(value, key=None):
    if isinstance(value, dict):
        for k, v in value.items():
            yield from strings_in(k)
            yield from strings_in(v, k)
    elif isinstance(value, list):
        for v in value:
            yield from strings_in(v, key)
    elif isinstance(value, str):
        yield key, value


def check_file(path, hashes):
    findings = []
    text = path.read_text(errors="replace")
    try:
        parsed = json.loads(text)
        pairs = list(strings_in(parsed))
    except json.JSONDecodeError:
        pairs = [(None, line) for line in text.splitlines()]
    for key, value in pairs:
        if key and TOKEN_KEY.match(str(key)) and value and value not in ALLOWED_TOKENS:
            findings.append(f"{path.name}: value under '{key}' is not a placeholder")
        for match in QUERY_TOKEN.finditer(value):
            if match.group(1) not in ALLOWED_TOKENS:
                findings.append(f"{path.name}: X-Plex-Token in a URL")
        for match in PLEX_TOKEN_SHAPE.finditer(value):
            word = match.group(0)
            # Plex tokens mix letters and digits; 20-letter identifiers
            # (grandparentRatingKey) do not. A digit-free token would still
            # be caught by the Keychain hash comparison below.
            if word not in ALLOWED_TOKENS and not NOT_A_TOKEN.match(word) and not word.startswith("u19") \
                    and re.search(r"\d", word) and re.search(r"[A-Za-z]", word):
                findings.append(f"{path.name}: Plex-token-shaped string {word[:3]}…")
        for match in URL_HOST.finditer(value):
            if not LOCAL_HOST.match(match.group(1)):
                findings.append(f"{path.name}: URL host {match.group(1)}")
        if key in ("address", "host") and re.search(r"[A-Za-z]", value) and not LOCAL_HOST.match(value):
            findings.append(f"{path.name}: host name under '{key}'")
        for match in DOMAIN.finditer(value):
            if not ALLOWED_DOMAIN.search(match.group(0)):
                findings.append(f"{path.name}: domain name {match.group(0)}")
        if PLEX_DIRECT.search(value):
            findings.append(f"{path.name}: plex.direct host")
        for match in IPV4.finditer(value):
            if not allowed_ip(match.groups()):
                findings.append(f"{path.name}: IPv4 address {match.group(0)}")
        for match in EMAIL.finditer(value):
            if not match.group(1).endswith(("example.invalid", "example.com", "getdusk.app")):
                findings.append(f"{path.name}: e-mail address at {match.group(1)}")
        for length, digests in hashes.items():
            for start in range(0, max(len(value) - length + 1, 0)):
                if hashlib.sha256(value[start:start + length].encode()).hexdigest() in digests:
                    findings.append(f"{path.name}: contains a captured Keychain value ({length} chars)")
                    break
    return sorted(set(findings))


def main():
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument("paths", nargs="*")
    p.add_argument("--captures", nargs="*", default=[str(CAPTURES)])
    args = p.parse_args()
    paths = [Path(x) for x in args.paths] or sorted(f for f in FIXTURES.rglob("*") if f.is_file())
    hashes = keychain_hashes(args.captures)
    findings = []
    for path in paths:
        findings += check_file(path, hashes)
    for line in findings:
        print(line)
    print(f"checked {len(paths)} files against {sum(len(v) for v in hashes.values())} captured Keychain values: "
          f"{'FAIL' if findings else 'clean'}", file=sys.stderr)
    sys.exit(1 if findings else 0)


if __name__ == "__main__":
    main()
