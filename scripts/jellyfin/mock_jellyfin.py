#!/usr/bin/env python3
"""Record-and-replay Jellyfin mock for DEBUG screenshot mode (docs/screenshots.md).

The Debug app runs with `-DuskScreenshotMode YES -DuskScreenshotJellyfin
http://127.0.0.1:<port>`: it starts signed in as a fixed Jellyfin user on a
fixed server id (`SERVER_PLACEHOLDER`, `USER_PLACEHOLDER`) with a fake token,
and every request goes to this script.

  mock_jellyfin.py serve  --port 47900 [--snapshot DIR] [--log requests.jsonl]
  mock_jellyfin.py record --port 47900 [--snapshot DIR] [--upstream http://jellyfin-demo]

`serve` answers from the snapshot only: a request is looked up by its
normalised key (method, lower-cased path, sorted query without tokens, device
fields and clock-relative dates), then by method and path alone. Anything else
gets an empty answer of the shape the path implies, and is logged as `MISS`.
Images are solid colours derived from the item id and image type, as in
`scripts/parity/parity_mock.py`. Writes (`POST`/`DELETE`) answer 204 and are
logged; nothing streams.

`record` is a proxy in front of the real server that fills the snapshot:

  * it signs in as the comparison user with its own DeviceId (name from
    DUSK_COMPARE_USERNAME or `duskcompare`, password from
    DUSK_COMPARE_PASSWORD or ~/.config/jellyfin-demo/compare-password), keeps
    the token in memory and logs the session out on exit;
  * it replaces the app's Authorization header with its own and maps the
    placeholder server and user ids to the real ones in requests, and back in
    responses, so the snapshot names neither;
  * it forwards GET and PlaybackInfo only; every other write is answered 204
    and never reaches the server; images are solid colours, or with
    --real-images the server's artwork passed through and never stored;
  * responses are scrubbed like scripts/jellyfin/record_fixtures.sh (tokens,
    play sessions, server name, LAN address, login dates).

Record the screens you need, one app launch each, then commit the snapshot.

`serve --server-id <32 hex> [--user-id <32 hex>] [--server-name NAME]` makes
the instance a server of its own: the placeholder ids and server name are
replaced in every answer and mapped back in requests before the lookup, so two
instances are two Jellyfin servers to the app (the mixed-roster rig,
`scripts/parity/roster.py`). The sign-in itself is answered locally, so the
app signs in through its real flow and stores: `POST /Users/AuthenticateByName`
accepts any name and password and returns the snapshot's user with the token
`mock-token-<server id>`; Quick Connect reports itself disabled.
"""
import argparse
import hashlib
import http.client
import json
import os
import re
import struct
import sys
import threading
import signal
import time
import urllib.parse
import zlib
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

HERE = os.path.dirname(os.path.abspath(__file__))
DEFAULT_SNAPSHOT = os.path.join(HERE, "mock-snapshot")
# Must match ScreenshotMode.jellyfinServerID / jellyfinUserID in the app.
SERVER_PLACEHOLDER = "feedfacefeedfacefeedfacefeedface"
USER_PLACEHOLDER = "5ca1ab1e5ca1ab1e5ca1ab1e5ca1ab1e"
SERVER_NAME = "jellyfin-demo"
RECORDER_DEVICE = "dusk-mock-recorder"
RECORDER_IDENTITY = ('MediaBrowser Client="Dusk", Device="Dusk%20Mock%20Recorder", '
                     f'DeviceId="{RECORDER_DEVICE}", Version="1.0"')

# Query parameters that never select content: credentials, device and session
# fields, and dates the app derives from its own clock.
VOLATILE = {"api_key", "apikey", "deviceid", "playsessionid", "tag", "maxstartdate", "minstartdate",
            "minenddate", "maxenddate", "nextupdatecutoff", "dateplayed", "_"}
ARRAY_PATHS = re.compile(r"/(specialfeatures|localtrailers|ancestors|images)$|^/users/public$|^/sessions$")
IMAGE_PATH = re.compile(r"^/items/([^/]+)/images/([^/]+)", re.IGNORECASE)
FORWARDED_WRITES = re.compile(r"^/items/[^/]+/playbackinfo$", re.IGNORECASE)
HOP_HEADERS = {"connection", "keep-alive", "proxy-connection", "transfer-encoding", "te", "trailer", "upgrade",
               "host", "content-length", "accept-encoding", "authorization", "x-emby-authorization",
               "x-emby-token", "x-mediabrowser-token"}

LOCK = threading.Lock()


class State:
    args = None
    log = None
    index = {}           # key -> file name
    path_index = {}      # "METHOD path" -> file name (first recorded)
    token = None
    server_id = None     # real, normalised
    user_id = None       # real, normalised
    # serve: this instance's identity (placeholders unless --server-id).
    serve_server_id = SERVER_PLACEHOLDER
    serve_user_id = USER_PLACEHOLDER
    serve_server_name = SERVER_NAME


def dashed(hex_id):
    return f"{hex_id[:8]}-{hex_id[8:12]}-{hex_id[12:16]}-{hex_id[16:20]}-{hex_id[20:]}"


def id_pattern(hex_id):
    return re.compile("-?".join([hex_id[:8], hex_id[8:12], hex_id[12:16], hex_id[16:20], hex_id[20:]]),
                      re.IGNORECASE)


def replace_ids(text, mapping):
    for source, target in mapping:
        text = id_pattern(source).sub(target, text)
    return text


def to_real(text):
    if not State.server_id:
        return text
    return replace_ids(text, [(SERVER_PLACEHOLDER, State.server_id), (USER_PLACEHOLDER, State.user_id)])


def to_placeholders(text):
    """serve: this instance's ids back to the snapshot's placeholders."""
    if State.serve_server_id == SERVER_PLACEHOLDER and State.serve_user_id == USER_PLACEHOLDER:
        return text
    return replace_ids(text, [(State.serve_server_id, SERVER_PLACEHOLDER), (State.serve_user_id, USER_PLACEHOLDER)])


def to_instance(data):
    """serve: the snapshot's placeholders and server name to this instance's."""
    if (State.serve_server_id, State.serve_user_id, State.serve_server_name) == \
            (SERVER_PLACEHOLDER, USER_PLACEHOLDER, SERVER_NAME):
        return data
    text = data.decode()
    text = text.replace(SERVER_PLACEHOLDER, State.serve_server_id).replace(USER_PLACEHOLDER, State.serve_user_id)
    text = text.replace(f'"ServerName": "{SERVER_NAME}"', f'"ServerName": {json.dumps(State.serve_server_name)}')
    return text.encode()


def key_for(method, target):
    parsed = urllib.parse.urlsplit(target)
    query = sorted((k.lower(), v) for k, v in urllib.parse.parse_qsl(parsed.query, keep_blank_values=True)
                   if k.lower() not in VOLATILE)
    path = parsed.path.lower().rstrip("/") or "/"
    return method, path, urllib.parse.urlencode(query)


def file_name(method, path, query):
    slug = re.sub(r"[^a-z0-9]+", "-", path).strip("-")[:80] or "root"
    digest = hashlib.sha1(f"{method} {path}?{query}".encode()).hexdigest()[:10]
    return f"{method.lower()}-{slug}-{digest}.json"


def load_snapshot(directory):
    path = os.path.join(directory, "index.json")
    if not os.path.exists(path):
        return
    with open(path) as handle:
        entries = json.load(handle)
    for entry in entries:
        key = (entry["method"], entry["path"], entry["query"])
        State.index[key] = entry["file"]
        State.path_index.setdefault(f"{entry['method']} {entry['path']}", entry["file"])


def save_snapshot(directory):
    entries = [{"method": m, "path": p, "query": q, "file": f} for (m, p, q), f in sorted(State.index.items())]
    with open(os.path.join(directory, "index.json"), "w") as handle:
        json.dump(entries, handle, indent=1, sort_keys=True)
        handle.write("\n")


def log(record):
    if not State.log:
        return
    with LOCK:
        State.log.write(json.dumps(record) + "\n")
        State.log.flush()


def solid_png(rgb, width=4, height=4):
    raw = b"".join(b"\x00" + bytes(rgb) * width for _ in range(height))

    def chunk(tag, data):
        return struct.pack(">I", len(data)) + tag + data + struct.pack(">I", zlib.crc32(tag + data) & 0xFFFFFFFF)

    return (b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", width, height, 8, 2, 0, 0, 0))
            + chunk(b"IDAT", zlib.compress(raw, 9)) + chunk(b"IEND", b""))


def identity_png(item_id, image_type):
    digest = hashlib.sha1(f"{item_id.lower().replace('-', '')}/{image_type.lower()}".encode()).digest()
    # Mid-range colours keep text over artwork readable.
    return solid_png([48 + b % 160 for b in digest[:3]])


def empty_answer(path):
    if ARRAY_PATHS.search(path):
        return []
    return {"Items": [], "TotalRecordCount": 0, "StartIndex": 0}


# MARK: - Scrubbing (record)

def scrub(value):
    if isinstance(value, dict):
        out = {}
        for key, item in value.items():
            if key == "AccessToken":
                item = "REDACTED_TOKEN"
            elif key == "PlaySessionId" and isinstance(item, str):
                item = "REDACTED_PLAY_SESSION"
            elif key == "RemoteEndPoint":
                item = "0.0.0.0"
            elif key == "ServerName" and isinstance(item, str):
                item = SERVER_NAME
            elif key == "LocalAddress" and isinstance(item, str):
                item = "http://192.0.2.1:8096"
            elif key in ("LastActivityDate", "LastLoginDate", "LastPlaybackCheckIn") and isinstance(item, str):
                item = "2026-01-01T00:00:00.0000000Z"
            else:
                item = scrub(item)
            out[key] = item
        return out
    if isinstance(value, list):
        return [scrub(item) for item in value]
    if isinstance(value, str):
        text = value
        if State.token:
            text = text.replace(State.token, "REDACTED_TOKEN")
        text = re.sub(r"(?i)(api_?key=)[^&\"]*", r"\1REDACTED_TOKEN", text)
        text = re.sub(r"(?i)(playsessionid=)[^&\"]*", r"\1REDACTED_PLAY_SESSION", text)
        return replace_ids(text, [(State.server_id, SERVER_PLACEHOLDER), (State.user_id, USER_PLACEHOLDER)])
    return value


def upstream_request(method, target, body=None, auth=True):
    upstream = urllib.parse.urlsplit(State.args.upstream)
    connection_class = http.client.HTTPSConnection if upstream.scheme == "https" else http.client.HTTPConnection
    connection = connection_class(upstream.netloc, timeout=60)
    headers = {"Accept": "application/json"}
    if body is not None:
        headers["Content-Type"] = "application/json"
    headers["Authorization"] = RECORDER_IDENTITY + (f', Token="{State.token}"' if auth and State.token else "")
    connection.request(method, upstream.path.rstrip("/") + target, body=body, headers=headers)
    response = connection.getresponse()
    data = response.read()
    connection.close()
    return response.status, response.getheader("Content-Type", ""), data


def sign_in():
    user = os.environ.get("DUSK_COMPARE_USERNAME") or "duskcompare"
    password = os.environ.get("DUSK_COMPARE_PASSWORD")
    if password is None:
        with open(os.path.expanduser("~/.config/jellyfin-demo/compare-password")) as handle:
            password = handle.read().rstrip("\n")
    status, _, data = upstream_request("POST", "/Users/AuthenticateByName",
                                       json.dumps({"Username": user, "Pw": password}).encode(), auth=False)
    if status != 200:
        sys.exit(f"Sign-in failed with HTTP {status}")
    result = json.loads(data)
    State.token = result["AccessToken"]
    State.server_id = result["ServerId"].replace("-", "").lower()
    State.user_id = result["User"]["Id"].replace("-", "").lower()


def sign_out():
    if State.token:
        try:
            status, _, _ = upstream_request("POST", "/Sessions/Logout")
            print(f"signed out of the upstream session (HTTP {status})", flush=True)
        except OSError as error:
            print(f"sign-out failed: {error}", flush=True)
        State.token = None


# MARK: - Handler

class Handler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, *_):
        pass

    def send_body(self, status, body, content_type="application/json"):
        self.send_response(status)
        self.send_header("Content-Type", content_type)
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        if self.command != "HEAD":
            self.wfile.write(body)

    def read_body(self):
        length = int(self.headers.get("Content-Length") or 0)
        return self.rfile.read(length) if length else None

    def handle_any(self):
        body = self.read_body()
        method = "GET" if self.command == "HEAD" else self.command
        _, path, query = key_for(method, self.path)
        image = IMAGE_PATH.match(urllib.parse.urlsplit(self.path).path)
        if image and method == "GET":
            log({"time": round(time.time(), 3), "method": method, "target": self.path, "result": "image"})
            if State.args.command == "record" and State.args.real_images:
                status, content_type, data = upstream_request("GET", to_real(self.path))
                return self.send_body(status, data, content_type or "image/jpeg")
            return self.send_body(200, identity_png(image.group(1), image.group(2)), "image/png")
        if State.args.command == "record":
            return self.record(method, path, query, body)
        _, path, query = key_for(method, to_placeholders(self.path))
        if method == "POST" and path == "/users/authenticatebyname":
            return self.authenticate()
        if method == "GET" and path == "/quickconnect/enabled":
            log({"time": round(time.time(), 3), "method": method, "target": self.path, "result": "local"})
            return self.send_body(200, b"false")
        return self.replay(method, path, query)

    def authenticate(self):
        """The sign-in, answered locally: any name and password is the
        snapshot's user on this instance."""
        log({"time": round(time.time(), 3), "method": "POST", "target": self.path, "result": "local"})
        name = State.path_index.get("GET /users/me")
        user = {}
        if name is not None:
            with open(os.path.join(State.args.snapshot, "responses", name), "rb") as handle:
                user = json.loads(to_instance(handle.read()))
        user.setdefault("Id", State.serve_user_id)
        user["ServerId"] = State.serve_server_id
        answer = {"User": user, "AccessToken": f"mock-token-{State.serve_server_id}",
                  "ServerId": State.serve_server_id, "SessionInfo": {"UserId": State.serve_user_id}}
        return self.send_body(200, json.dumps(answer).encode())

    def replay(self, method, path, query):
        name = State.index.get((method, path, query))
        result = "hit"
        if name is None:
            name = State.path_index.get(f"{method} {path}")
            result = "path"
        if name is None:
            result = "MISS"
        log({"time": round(time.time(), 3), "method": method, "target": self.path, "result": result})
        if name is not None:
            with open(os.path.join(State.args.snapshot, "responses", name), "rb") as handle:
                return self.send_body(200, to_instance(handle.read()))
        if method in ("POST", "DELETE"):
            return self.send_body(204, b"")
        return self.send_body(200, json.dumps(empty_answer(path)).encode())

    def record(self, method, path, query, body):
        if method != "GET" and not FORWARDED_WRITES.match(path):
            log({"time": round(time.time(), 3), "method": method, "target": self.path, "result": "local"})
            return self.send_body(204, b"")
        target = to_real(self.path)
        status, content_type, data = upstream_request(method, target, to_real(body.decode()).encode() if body else None)
        result = f"upstream {status}"
        if status == 200 and "json" in content_type:
            scrubbed = json.dumps(scrub(json.loads(data)), indent=1, sort_keys=True).encode() + b"\n"
            name = file_name(method, path, query)
            with LOCK:
                with open(os.path.join(State.args.snapshot, "responses", name), "wb") as handle:
                    handle.write(scrubbed)
                State.index[(method, path, query)] = name
                save_snapshot(State.args.snapshot)
            log({"time": round(time.time(), 3), "method": method, "target": self.path, "result": result})
            return self.send_body(200, scrubbed)
        log({"time": round(time.time(), 3), "method": method, "target": self.path, "result": result})
        if status == 204 or not data:
            return self.send_body(status, b"")
        return self.send_body(status, data, content_type or "application/octet-stream")

    do_GET = do_HEAD = do_POST = do_DELETE = handle_any


class Server(ThreadingHTTPServer):
    daemon_threads = True

    def handle_error(self, request, client_address):
        # The app is terminated mid-request between screens.
        if not isinstance(sys.exc_info()[1], (BrokenPipeError, ConnectionResetError)):
            super().handle_error(request, client_address)


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("command", choices=["serve", "record"])
    parser.add_argument("--port", type=int, default=47900)
    parser.add_argument("--snapshot", default=DEFAULT_SNAPSHOT)
    parser.add_argument("--log")
    parser.add_argument("--upstream", default="http://jellyfin-demo")
    parser.add_argument("--real-images", action="store_true",
                        help="record: pass the server's artwork through (never stored), for side-by-side captures")
    parser.add_argument("--server-id", help="serve: this instance's server id (32 hex; default the placeholder)")
    parser.add_argument("--user-id", help="serve: this instance's user id (32 hex; default the placeholder)")
    parser.add_argument("--server-name", help=f"serve: this instance's server name (default {SERVER_NAME})")
    State.args = parser.parse_args()
    for value in (State.args.server_id, State.args.user_id):
        if value and not re.fullmatch(r"[0-9a-f]{32}", value):
            parser.error(f"not 32 lower-case hex digits: {value}")
    State.serve_server_id = State.args.server_id or SERVER_PLACEHOLDER
    State.serve_user_id = State.args.user_id or USER_PLACEHOLDER
    State.serve_server_name = State.args.server_name or SERVER_NAME
    os.makedirs(os.path.join(State.args.snapshot, "responses"), exist_ok=True)
    load_snapshot(State.args.snapshot)
    if State.args.log:
        State.log = open(State.args.log, "a")
    if State.args.command == "record":
        sign_in()
    signal.signal(signal.SIGTERM, lambda *_: (_ for _ in ()).throw(KeyboardInterrupt()))
    server = Server(("127.0.0.1", State.args.port), Handler)
    print(f"mock_jellyfin {State.args.command} on http://127.0.0.1:{State.args.port}", flush=True)
    try:
        server.serve_forever()
    except KeyboardInterrupt:
        pass
    finally:
        sign_out()


if __name__ == "__main__":
    main()
