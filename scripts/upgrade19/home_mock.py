#!/usr/bin/env python3
"""plex.tv + PMS mock with a Plex Home, for the 1.9 upgrade rig.

Wraps `scripts/parity/parity_mock.py` (and through it
`scripts/mock_large_plex.py`) without editing either. Dusk reaches it in
screenshot mode (`-DuskScreenshotMode YES -DuskScreenshotPlexTV
http://127.0.0.1:<port>`), where the account token is the fixed
`dusk-screenshot-demo-token`; everything else (Home bootstrap, member
switch, PIN, remembered member token, defaults, downloads) runs Dusk's real
code and real stores.

--home adds a three-member Plex Home:

  id  uuid       title       PIN   token
  1   rigowner   Rig Owner   -     dusk-screenshot-demo-token (the account)
  2   rigbee     Rig Bee     1234  rig-member-token-bee
  3   rigcee     Rig Cee     -     rig-member-token-cee

Without --home the account is alone (homeSize 1), like an account without a
Plex Home. `/api/v2/user` answers for whichever token the request carries, so
a remembered member token validates as that member. A wrong PIN is a 401.

Usage: home_mock.py --port 47900 --log requests.jsonl [--home]
"""
import argparse
import json
import os
import sys
import threading
import time

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.join(HERE, "..", "parity"))
sys.path.insert(0, os.path.join(HERE, ".."))
import mock_large_plex as base  # noqa: E402
import parity_mock  # noqa: E402

OWNER_TOKEN = "dusk-screenshot-demo-token"
MEMBERS = [
    # id, uuid, title, pin, token
    (1, "rigowner", "Rig Owner", None, OWNER_TOKEN),
    (2, "rigbee", "Rig Bee", "1234", "rig-member-token-bee"),
    (3, "rigcee", "Rig Cee", None, "rig-member-token-cee"),
]
HOME = False


def home_user(member):
    mid, uuid, title, pin, _ = member
    return {"id": mid, "uuid": uuid, "title": title, "username": uuid if mid == 1 else "",
            "email": f"{uuid}@example.invalid" if mid == 1 else "", "friendlyName": title, "thumb": "",
            "hasPassword": mid == 1, "restricted": False, "admin": mid == 1, "guest": False,
            "protected": pin is not None, "home": True}


def account(member):
    mid, uuid, title, _, token = member
    return {"id": mid, "uuid": uuid, "username": uuid, "title": title, "friendlyName": title,
            "email": f"{uuid}@example.invalid", "thumb": "", "authToken": token,
            "homeSize": len(MEMBERS) if HOME else 1, "homeAdmin": mid == 1,
            "subscription": {"active": True, "status": "Active", "plan": "lifetime", "features": []},
            "settings": []}


class HomeHandler(parity_mock.ParityHandler):
    def request_token(self, q):
        return self.headers.get("X-Plex-Token") or q.get("X-Plex-Token") or OWNER_TOKEN

    def plextv(self, path, q):
        token = self.request_token(q)
        if path in ("/api/v2/user", "/user", "/users/account", "/api/v2/user/"):
            member = next((m for m in MEMBERS if m[4] == token), None)
            if member is None or (not HOME and member[0] != 1):
                self._json({"errors": [{"code": 1001, "message": "User could not be authenticated"}]}, 401)
            else:
                self._json(account(member))
        elif path == "/api/v2/home/users":
            members = MEMBERS if HOME else MEMBERS[:1]
            self._json({"id": 1, "name": "Rig Home", "guestUserID": None, "subscription": True,
                        "users": [home_user(m) for m in members]})
        elif path.startswith("/api/home/users/") and path.endswith("/switch"):
            ident = path.split("/")[4]
            member = next((m for m in MEMBERS if str(m[0]) == ident or m[1] == ident), None)
            if not HOME or member is None:
                self._json({"errors": [{"code": 1002, "message": "No such user"}]}, 404)
            elif member[3] is not None and q.get("pin") != member[3]:
                self._json({"errors": [{"code": 1041, "message": "Invalid PIN"}]}, 401)
            else:
                self._json(account(member))
        else:
            super().plextv(path, q)


def main():
    global HOME
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument("--port", type=int, required=True, help="plex.tv mock; the PMS listens on port + 1")
    p.add_argument("--log", required=True, help="JSON-lines request log (appended)")
    p.add_argument("--home", action="store_true", help="serve the three-member Plex Home")
    p.add_argument("--movies", type=int, default=200)
    p.add_argument("--shows", type=int, default=120, help="at least ~80 (the base mock samples watched shows)")
    args = p.parse_args()

    HOME = args.home
    parity_mock.LOG_FILE = open(args.log, "a", buffering=1)
    mock_args = argparse.Namespace(rtt=0, scan_us=0, item_us=0, collection_mode=2, collection_ignores_sort=False)
    lib = base.Library(args.movies, args.shows)
    db = threading.BoundedSemaphore(4)
    images = base.ImageBank(None)

    def make(role):
        return type("H", (HomeHandler,), {"lib": lib, "role": role, "args": mock_args, "db": db,
                                          "port": args.port, "photos": None, "images": images})

    for role, port in (("plextv", args.port), ("pms", args.port + 1)):
        httpd = base.FastServer(("127.0.0.1", port), make(role))
        threading.Thread(target=httpd.serve_forever, daemon=True).start()
    print(f"home mock ready on :{args.port}/:{args.port + 1} home={HOME}", flush=True)
    while True:
        time.sleep(3600)


if __name__ == "__main__":
    main()
