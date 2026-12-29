"""
Firebase relay for server.py (Firebase Realtime Database REST API, Python standard library only).

Your two Flutter apps talk to Firebase exactly like before; the laptop joins the same database:

  tracker app    --PUT  car/location -->  Firebase  --GET-->  laptop  (position + true-north heading, unchanged format)
  controller app --POST robocar/cmds  -->  Firebase  --GET-->  laptop  (mode, drive, destination, e-stop; then deleted)
  controller app <--GET robocar/status --  Firebase  <--PUT--  laptop  (everything the screen shows, twice a second)
  controller app <--GET robocar/ack    --  Firebase  <--PUT--  laptop  (answer to important commands such as Go)

The car itself still talks to the laptop over the local Wi-Fi (HTTP). Only the apps use the internet.
Safety: a command older than 3 s (measured with Firebase's own server clock) is dropped so a laptop that was offline
never replays old driving commands. An emergency stop is always applied.
"""
import http.client
import json
import threading
import time
import urllib.parse

DEFAULT_URL = "https://car-nav-45757-default-rtdb.firebaseio.com"
ROOT = "robocar"
MAX_CMD_AGE_MS = 3000


class _Db:
    """One persistent connection (keep-alive: no TLS handshake per request)."""

    def __init__(self, base):
        u = urllib.parse.urlparse(base.rstrip("/"))
        self.tls, self.host, self.prefix, self.conn = u.scheme == "https", u.netloc, u.path.rstrip("/"), None

    def call(self, method, path, body=None):
        data = None if body is None else json.dumps(body)
        for attempt in (0, 1):
            try:
                if self.conn is None:
                    cls = http.client.HTTPSConnection if self.tls else http.client.HTTPConnection
                    self.conn = cls(self.host, timeout=5)
                self.conn.request(method, f"{self.prefix}/{path}.json", body=data,
                                  headers={"Content-Type": "application/json"})
                r = self.conn.getresponse()
                raw = r.read()
                if r.status >= 400:
                    raise RuntimeError(f"HTTP {r.status} {raw[:80]!r}")
                return json.loads(raw) if raw else None
            except Exception:
                try:
                    if self.conn:
                        self.conn.close()
                except Exception:
                    pass
                self.conn = None
                if attempt:
                    raise


class FirebaseBridge:
    def __init__(self, base, ingest, control, status, root=ROOT, log=print):
        self.base, self.root, self.log = base, root, log
        self.ingest, self.control, self.status = ingest, control, status   # callbacks into server.py
        self.offset = None            # Firebase server clock minus ours, in ms
        self._warned = 0.0
        self.ok = False

    def start(self):
        threading.Thread(target=self._data_loop, daemon=True, name="fb-data").start()
        threading.Thread(target=self._cmd_loop, daemon=True, name="fb-cmd").start()

    def _warn(self, e):
        self.ok = False
        if time.time() - self._warned > 30:
            self._warned = time.time()
            self.log(f"[firebase] {e} - does the laptop have internet? (LAN mode keeps working)")

    # ---- location in, status out ----
    def _data_loop(self):
        db, last_ts, last_pub, last_clock, seq = _Db(self.base), None, 0.0, 0.0, 0
        while True:
            try:
                now = time.time()
                if now - last_clock >= 10:                      # learn Firebase's clock to judge command age
                    db.call("PUT", f"{self.root}/clock", {".sv": "timestamp"})
                    v = db.call("GET", f"{self.root}/clock")
                    if isinstance(v, (int, float)):
                        self.offset, last_clock = v - time.time() * 1000.0, now
                loc = db.call("GET", "car/location")            # written by the tracker app, same format as before
                if isinstance(loc, dict) and loc.get("ts") != last_ts:
                    last_ts = loc.get("ts")
                    self.ingest(loc)
                if now - last_pub >= 0.5:
                    st = self.status()
                    seq += 1
                    st["seq"] = seq                              # the controller treats a frozen seq as "laptop offline"
                    db.call("PUT", f"{self.root}/status", st)
                    last_pub = now
                self.ok = True
            except Exception as e:
                self._warn(e)
                time.sleep(2)
            time.sleep(0.2)

    # ---- commands in ----
    def _cmd_loop(self):
        db = _Db(self.base)
        try:
            db.call("DELETE", f"{self.root}/cmds")              # start clean: never replay commands from before
        except Exception as e:
            self._warn(e)
        while True:
            try:
                cmds = db.call("GET", f"{self.root}/cmds")
                if isinstance(cmds, dict) and cmds:
                    keys = sorted(cmds)                          # push keys are chronological
                    fb_now = None if self.offset is None else time.time() * 1000.0 + self.offset
                    for k in keys:
                        m = cmds[k]
                        body = m.get("body") if isinstance(m, dict) else None
                        if not isinstance(body, dict):
                            continue
                        t = m.get("t")
                        age = 0 if fb_now is None or not isinstance(t, (int, float)) else fb_now - t
                        if age > MAX_CMD_AGE_MS and not body.get("estop"):
                            reply, code = {"error": "command too old (the laptop was offline?)"}, 410
                        else:
                            reply, code = self.control(body)
                        if m.get("ack"):
                            db.call("PUT", f"{self.root}/ack",
                                    {"key": k, "ok": code == 200, "error": reply.get("error"), "state": reply.get("state")})
                    db.call("PATCH", f"{self.root}/cmds", {k: None for k in keys})   # delete what we handled
            except Exception as e:
                self._warn(e)
                time.sleep(2)
            time.sleep(0.08)
