#!/usr/bin/env python3
"""Fake IPTV panel for Dusk's server login (the Xtream Codes player API):
`player_api.php`, `get.php` (m3u_plus) and `xmltv.php`, plus `/live/<user>/
<pass>/<id>.m3u8`, which 302s to Apple's public unencrypted HLS samples.

Accounts: dusk / test (active, expires in a year), late / test (expired),
off / test (disabled). Anything else answers {"user_info":{"auth":0}}.
The m3u_plus list also carries two movie and one series entry, which Dusk
skips. Every request is logged (password masked).

Usage: python3 scripts/iptv_login_test_panel.py [port]   (default 47895)
Seed in screenshot mode: -DuskScreenshotIPTVServer http://127.0.0.1:47895
-DuskScreenshotIPTVUsername dusk -DuskScreenshotIPTVPassword test
See docs/iptv.md → Server login."""
import datetime as dt
import json
import sys
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import parse_qs, urlparse

PORT = int(sys.argv[1]) if len(sys.argv) > 1 else 47895
HOST = f"http://127.0.0.1:{PORT}"
APPLE = "https://devstreaming-cdn.apple.com/videos/streaming/examples"
ACCOUNTS = {"dusk": ("test", "Active"), "late": ("test", "Expired"), "off": ("test", "Disabled")}
CHANNELS = [
    (101, "dusk.news", "News 24", "News", f"{APPLE}/bipbop_16x9/bipbop_16x9_variant.m3u8"),
    (102, "dusk.sports", "Sports One", "Sports", f"{APPLE}/img_bipbop_adv_example_fmp4/master.m3u8"),
    (103, "dusk.cinema", "Cinema Plus", "Movies", f"{APPLE}/bipbop_4x3/bipbop_4x3_variant.m3u8"),
    (104, "dusk.nature", "Nature One", "Documentary", f"{APPLE}/img_bipbop_adv_example_ts/master.m3u8"),
]
SHOWS = {
    "dusk.news": ["Morning Briefing", "Business Hour", "World Report", "Evening News"],
    "dusk.sports": ["Match of the Week", "Highlights", "Studio Talk", "Late Kick-Off"],
    "dusk.cinema": ["Classic Feature", "Short Films", "Director's Choice", "Night Movie"],
    "dusk.nature": ["Ocean Life", "Mountains", "Wild Cities", "Night Sky"],
}


def account(query):
    user = query.get("username", [""])[0]
    password = query.get("password", [""])[0]
    known = ACCOUNTS.get(user)
    if not known or known[0] != password:
        return None
    return user, password, known[1]


def user_info(user, password, status):
    now = int(time.time())
    exp = now + 365 * 86400 if status != "Expired" else now - 3 * 86400
    return {
        "user_info": {
            "username": user, "password": password, "message": "", "auth": 1, "status": status,
            "exp_date": str(exp), "is_trial": "0", "active_cons": "0", "created_at": str(now - 86400),
            "max_connections": "1", "allowed_output_formats": ["m3u8", "ts"],
        },
        "server_info": {"url": "127.0.0.1", "port": str(PORT), "server_protocol": "http",
                        "timezone": "UTC", "timestamp_now": now},
    }


def playlist(user, password):
    lines = [f'#EXTM3U url-tvg="{HOST}/xmltv.php?username={user}&password={password}"']
    for stream_id, tvg_id, name, group, _ in CHANNELS:
        lines.append(f'#EXTINF:-1 tvg-id="{tvg_id}" tvg-name="{name}" tvg-logo="" group-title="{group}",{name}')
        lines.append(f"{HOST}/live/{user}/{password}/{stream_id}.m3u8")
    for vod_id, name in [(9001, "Sample Movie"), (9002, "Another Movie")]:
        lines.append(f'#EXTINF:-1 tvg-id="" tvg-name="{name}" group-title="Movies",{name}')
        lines.append(f"{HOST}/movie/{user}/{password}/{vod_id}.mp4")
    lines.append('#EXTINF:-1 tvg-id="" tvg-name="Sample Show S01 E01" group-title="Series",Sample Show S01 E01')
    lines.append(f"{HOST}/series/{user}/{password}/9101.mp4")
    return "\n".join(lines) + "\n"


def guide():
    now = dt.datetime.now(dt.timezone.utc).replace(minute=0, second=0, microsecond=0)
    out = ['<?xml version="1.0" encoding="UTF-8"?>', "<tv>"]
    for _, tvg_id, name, _, _ in CHANNELS:
        out.append(f'<channel id="{tvg_id}"><display-name>{name}</display-name></channel>')
    fmt = "%Y%m%d%H%M%S +0000"
    for _, tvg_id, _, _, _ in CHANNELS:
        start = now - dt.timedelta(hours=12)
        for index in range(48):
            stop = start + dt.timedelta(minutes=60 if index % 2 == 0 else 90)
            title = SHOWS[tvg_id][index % 4]
            out.append(f'<programme start="{start.strftime(fmt)}" stop="{stop.strftime(fmt)}" channel="{tvg_id}">'
                       f"<title>{title}</title><desc>{title} on {tvg_id.split('.')[1].title()}.</desc></programme>")
            start = stop
    out.append("</tv>")
    return "\n".join(out) + "\n"


class Handler(BaseHTTPRequestHandler):
    def do_GET(self):
        url = urlparse(self.path)
        query = parse_qs(url.query)
        path = url.path.rstrip("/")
        if path.endswith("/player_api.php"):
            login = account(query)
            if not login:
                return self.send(200, json.dumps({"user_info": {"auth": 0}}), "application/json")
            return self.send(200, json.dumps(user_info(*login)), "application/json")
        if path.endswith("/get.php") or path.endswith("/xmltv.php"):
            login = account(query)
            if not login or login[2] != "Active":
                return self.send(403, "Forbidden\n", "text/plain")
            if path.endswith("/get.php"):
                return self.send(200, playlist(login[0], login[1]), "audio/x-mpegurl")
            return self.send(200, guide(), "application/xml")
        parts = path.split("/")
        if len(parts) >= 5 and parts[-4] == "live":
            user, password, file = parts[-3], parts[-2], parts[-1]
            stream_id = file.split(".")[0]
            target = next((c[4] for c in CHANNELS if str(c[0]) == stream_id), None)
            if account({"username": [user], "password": [password]}) and target:
                self.send_response(302)
                self.send_header("Location", target)
                self.end_headers()
                return
        self.send(404, "Not found\n", "text/plain")

    def send(self, status, body, content_type):
        data = body.encode()
        self.send_response(status)
        self.send_header("Content-Type", content_type)
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def log_message(self, fmt, *args):
        line = fmt % args
        for name in ("password=", "/test/"):
            line = line.replace(name + "test", name + "***") if name.endswith("=") else line.replace(name, "/***/")
        sys.stderr.write(f"{self.log_date_time_string()} {line}\n")


if __name__ == "__main__":
    print(f"Fake IPTV panel on {HOST} (dusk/test active, late/test expired, off/test disabled)")
    ThreadingHTTPServer(("127.0.0.1", PORT), Handler).serve_forever()
