#!/usr/bin/env python3
"""plex.tv + one PMS per Plex account, for the mixed-roster rig (roster.py).

Wraps `scripts/parity/parity_mock.py` (and through it
`scripts/mock_large_plex.py`) without editing either. The app reaches plex.tv
here through `-DuskScreenshotPlexTV http://127.0.0.1:<port>` without
`-DuskScreenshotMode`, so it signs in with its real PIN flow and keeps the
token in its real Keychain.

  roster_mock.py --port 47800 --log requests.jsonl --plex 2 [--home 1] [--shared]

  * Plex account i (0-based) is `Roster Plex <i+1>` with uuid `rosterplex<i>`
    and token `roster-plex-<i>`. Its server `Roster NAS <i+1>` (its own
    machine identifier) listens on port + 1 + i. Account 0 has the parity
    library (300 movies, 120 shows); later accounts 200 / 90.
  * PINs: every `POST /api/v2/pins` takes the next account in order, and is
    approved at once (`GET /api/v2/pins/<id>` carries its token). Once every
    account has a PIN, later PINs repeat the last account.
  * `--home i` gives account i a three-member Plex Home: the owner, Rig Bee
    (PIN 1234, token `roster-plex-<i>-bee`) and Rig Cee (`roster-plex-<i>-cee`).
    `/api/v2/user`, `/api/v2/home/users` and the switch answer for whichever
    token the request carries; a wrong PIN is a 401.
  * `--shared`: every account also lists account 0's server (the shared-server
    case of plan §4.3).
  * With `--plex 0` plex.tv knows no account: every token is a 401, which is
    what a Jellyfin-only roster's app never asks for anyway.

Every request is appended to --log as a JSON line with its role (`plextv`,
`pms0`, `pms1`, …), like parity_mock.py.
"""
import argparse
import json
import os
import sys
import threading
import time

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
sys.path.insert(0, os.path.join(HERE, ".."))
import mock_large_plex as base  # noqa: E402
import parity_mock  # noqa: E402

ACCOUNTS = []          # filled in main()
HOME_ACCOUNT = None
SHARED = False
PINS = {}              # pin id -> account index
PIN_LOCK = threading.Lock()


class Account:
    def __init__(self, index, port):
        self.index = index
        self.uuid = f"rosterplex{index}"
        self.title = f"Roster Plex {index + 1}"
        self.token = f"roster-plex-{index}"
        self.server_id = f"rosterserver{index:028d}"
        self.server_name = f"Roster NAS {index + 1}"
        self.server_token = f"roster-server-token-{index}"
        self.pms_port = port + 1 + index

    def members(self):
        """(id, uuid, title, pin, token) of the Home, the owner first."""
        owner = (1, self.uuid, self.title, None, self.token)
        if HOME_ACCOUNT != self.index:
            return [owner]
        return [owner,
                (2, f"{self.uuid}bee", "Rig Bee", "1234", f"{self.token}-bee"),
                (3, f"{self.uuid}cee", "Rig Cee", None, f"{self.token}-cee")]

    def resource(self):
        return {
            "name": self.server_name, "product": "Plex Media Server", "productVersion": "1.42.1.10060",
            "platform": "Linux", "platformVersion": "6.8", "device": "Docker", "clientIdentifier": self.server_id,
            "createdAt": "2023-01-01T00:00:00Z", "lastSeenAt": "2026-10-19T09:00:00Z",
            "provides": "server", "ownerId": None, "sourceTitle": None, "publicAddress": "127.0.0.1",
            "accessToken": self.server_token, "owned": True, "home": False, "synced": False,
            "relay": True, "presence": True, "httpsRequired": False, "publicAddressMatches": True,
            "dnsRebindingProtection": False, "natLoopbackSupported": True,
            "connections": [{"protocol": "http", "address": "127.0.0.1", "port": self.pms_port,
                             "uri": f"http://127.0.0.1:{self.pms_port}", "local": True, "relay": False,
                             "IPv6": False}]}


def find_token(token):
    """(account, member) for a token, or (None, None)."""
    for account in ACCOUNTS:
        for member in account.members():
            if member[4] == token:
                return account, member
    return None, None


def user_json(account, member):
    mid, uuid, title, _, token = member
    return {"id": mid, "uuid": uuid, "username": uuid, "title": title, "friendlyName": title,
            "email": f"{uuid}@example.invalid", "thumb": "", "authToken": token,
            "homeSize": len(account.members()), "homeAdmin": mid == 1,
            "subscription": {"active": True, "status": "Active", "plan": "lifetime", "features": []},
            "settings": []}


def home_user_json(member):
    mid, uuid, title, pin, _ = member
    return {"id": mid, "uuid": uuid, "title": title, "username": uuid if mid == 1 else "",
            "email": f"{uuid}@example.invalid" if mid == 1 else "", "friendlyName": title, "thumb": "",
            "hasPassword": mid == 1, "restricted": False, "admin": mid == 1, "guest": False,
            "protected": pin is not None, "home": True}


class RosterHandler(parity_mock.ParityHandler):
    account = None     # PMS handlers: the account whose server this is

    def _json(self, obj, status=200):
        text = json.dumps(obj)
        if self.account is not None:
            text = text.replace(base.SERVER_ID, self.account.server_id).replace(
                '"Big NAS"', json.dumps(self.account.server_name))
        self._send(text.encode(), status=status)

    def request_token(self, q):
        return self.headers.get("X-Plex-Token") or q.get("X-Plex-Token") or ""

    def unauthorized(self):
        self._json({"errors": [{"code": 1001, "message": "User could not be authenticated"}]}, 401)

    def pin_json(self, pin_id):
        index = PINS[pin_id]
        return {"id": pin_id, "code": f"RS{pin_id:02d}", "product": "Dusk", "trusted": False,
                "clientIdentifier": self.headers.get("X-Plex-Client-Identifier") or "dusk",
                "expiresIn": 1800, "createdAt": "2026-01-01T00:00:00Z", "expiresAt": "2099-01-01T00:00:00Z",
                "authToken": ACCOUNTS[index].token, "newRegistration": None}

    def plextv(self, path, q):
        if path == "/api/v2/pins" and self.command == "POST":
            if not ACCOUNTS:
                return self._json({"errors": [{"code": 1000, "message": "No account"}]}, 400)
            with PIN_LOCK:
                pin_id = len(PINS) + 1
                PINS[pin_id] = min(len(PINS), len(ACCOUNTS) - 1)
            return self._json(self.pin_json(pin_id), 201)
        if path.startswith("/api/v2/pins/"):
            try:
                pin_id = int(path.rsplit("/", 1)[1])
            except ValueError:
                pin_id = -1
            if pin_id not in PINS:
                return self._json({"errors": [{"code": 1020, "message": "Code not found or expired"}]}, 404)
            return self._json(self.pin_json(pin_id))

        account, member = find_token(self.request_token(q))
        if account is None:
            return self.unauthorized()
        if path in ("/api/v2/user", "/user", "/users/account", "/api/v2/user/"):
            self._json(user_json(account, member))
        elif path == "/api/v2/home/users":
            self._json({"id": account.index + 1, "name": f"{account.title} Home", "guestUserID": None,
                        "subscription": True, "users": [home_user_json(m) for m in account.members()]})
        elif path.startswith("/api/home/users/") and path.endswith("/switch"):
            ident = path.split("/")[4]
            target = next((m for m in account.members() if str(m[0]) == ident or m[1] == ident), None)
            if target is None or len(account.members()) == 1:
                self._json({"errors": [{"code": 1002, "message": "No such user"}]}, 404)
            elif target[3] is not None and q.get("pin") != target[3]:
                self._json({"errors": [{"code": 1041, "message": "Invalid PIN"}]}, 401)
            else:
                self._json(user_json(account, target))
        elif path == "/api/v2/resources":
            servers = [account.resource()]
            if SHARED and account.index != 0:
                shared = ACCOUNTS[0].resource()
                shared.update(owned=False, sourceTitle=ACCOUNTS[0].title, accessToken=f"{account.server_token}-shared")
                servers.append(shared)
            self._json(servers)
        else:
            super().plextv(path, q)


def main():
    global HOME_ACCOUNT, SHARED
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument("--port", type=int, required=True, help="plex.tv; account i's PMS listens on port + 1 + i")
    p.add_argument("--log", required=True, help="JSON-lines request log (appended)")
    p.add_argument("--plex", type=int, default=1, help="number of Plex accounts (0 or more)")
    p.add_argument("--home", type=int, help="the account (0-based) with a Plex Home and a PIN member")
    p.add_argument("--shared", action="store_true", help="every account also reaches account 0's server")
    p.add_argument("--epoch", type=int, default=int(time.time()))
    args = p.parse_args()

    HOME_ACCOUNT, SHARED = args.home, args.shared
    base.NOW = args.epoch
    parity_mock.LOG_FILE = open(args.log, "a", buffering=1)
    mock_args = argparse.Namespace(rtt=0, scan_us=0, item_us=0, collection_mode=2, collection_ignores_sort=False)
    images = base.ImageBank(None)
    db = threading.BoundedSemaphore(4)
    ACCOUNTS.extend(Account(i, args.port) for i in range(args.plex))

    def make(role, account, lib):
        return type("H", (RosterHandler,), {"lib": lib, "role": role, "args": mock_args, "db": db,
                                            "port": args.port, "photos": None, "images": images,
                                            "account": account})

    servers = [(args.port, make("plextv", None, None))]
    for account in ACCOUNTS:
        lib = base.Library(300, 120) if account.index == 0 else base.Library(200, 90)
        servers.append((account.pms_port, make(f"pms{account.index}", account, lib)))
    for port, handler in servers:
        httpd = base.FastServer(("127.0.0.1", port), handler)
        threading.Thread(target=httpd.serve_forever, daemon=True).start()
    print(f"roster mock ready on :{args.port} plex={args.plex} home={args.home} shared={args.shared}", flush=True)
    while True:
        time.sleep(3600)


if __name__ == "__main__":
    main()
