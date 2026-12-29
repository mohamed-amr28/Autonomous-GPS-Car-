"""
Run: python test_firebase.py
A local fake of Firebase's REST API (GET/PUT/POST/PATCH/DELETE on /<path>.json, server timestamps, push keys) plays the
database. The test then acts as the tracker app, the controller app and the car, against the real server.py + bridge.
"""
import http.client
import json
import logging
import os
import tempfile
import threading
import time

from flask import Flask, jsonify, request
from werkzeug.serving import make_server

import server

server.CFG_PATH = os.path.join(tempfile.mkdtemp(), "cfg.json")
server.LOG_DIR = tempfile.mkdtemp()

# ---------------------------------------------------------------- fake Firebase
TREE, COUNTER = {}, [0]
fake = Flask("fake_rtdb")


def _resolve(v):
    if isinstance(v, dict):
        if v == {".sv": "timestamp"}:
            return int(time.time() * 1000)
        return {k: _resolve(x) for k, x in v.items()}
    return v


def _node(path, create=False):
    cur = TREE
    for part in [p for p in path.split("/") if p]:
        if not isinstance(cur, dict):
            return None
        if part not in cur:
            if not create:
                return None
            cur[part] = {}
        cur = cur[part]
    return cur


def _set(path, value):
    parts = [p for p in path.split("/") if p]
    parent = _node("/".join(parts[:-1]), create=True)
    if value is None:
        parent.pop(parts[-1], None)
    else:
        parent[parts[-1]] = value


@fake.route("/<path:p>.json", methods=["GET", "PUT", "PATCH", "POST", "DELETE"])
def rtdb(p):
    m = request.method
    if m == "GET":
        return jsonify(_node(p))
    body = _resolve(request.get_json(force=True, silent=True))
    if m == "PUT":
        _set(p, body)
        return jsonify(body)
    if m == "PATCH":
        for k, v in body.items():
            _set(p + "/" + k, v)
        return jsonify(body)
    if m == "POST":
        COUNTER[0] += 1
        key = f"-N{COUNTER[0]:08d}"
        _set(p + "/" + key, body)
        return jsonify(name=key)
    _set(p, None)
    return jsonify(None)


logging.getLogger('werkzeug').setLevel(logging.ERROR)
srv = make_server("127.0.0.1", 9100, fake, threaded=True)
threading.Thread(target=srv.serve_forever, daemon=True).start()
BASE = "http://127.0.0.1:9100"


def db(method, path, body=None):
    c = http.client.HTTPConnection("127.0.0.1", 9100, timeout=5)
    c.request(method, f"/{path}.json", body=None if body is None else json.dumps(body), headers={"Content-Type": "application/json"})
    raw = c.getresponse().read()
    c.close()
    return json.loads(raw) if raw else None


def check(name, cond, extra=""):
    print(("PASS" if cond else "FAIL"), name, extra)
    assert cond, name


def wait(fn, secs=5.0, step=0.1):
    t0 = time.time()
    while time.time() - t0 < secs:
        v = fn()
        if v:
            return v
        time.sleep(step)
    return None


# ---------------------------------------------------------------- start the real server's bridge
bridge = server.start_firebase(BASE, "robocar")
car = server.app.test_client()
LAT, LNG, N1 = 31.2000, 29.9000, 1 / 111320.0
seq = [0]


def car_post(**kw):
    seq[0] += 1
    base = dict(seq=seq[0], front_cm=200, left_cm=200, right_cm=200, rear_cm=200, phase="DRIVE", battery_pct=90, battery_v=11.8)
    base.update(kw)
    return car.post("/car/telemetry", json=base).get_json()


def tracker(lat=LAT, heading=0.0):                 # exactly the OLD tracker payload
    db("PUT", "car/location", dict(lat=lat, lon=LNG, accuracy=4.0, speed=0.3, heading=heading, ts=int(time.time() * 1000) + seq[0]))
    seq[0] += 1


def controller(body, ack=True, age_ms=0):          # what the controller app does
    msg = dict(body=body, t={".sv": "timestamp"})
    if age_ms:
        msg["t"] = int(time.time() * 1000) - age_ms
    if ack:
        msg["ack"] = True
    return db("POST", "robocar/cmds", msg)["name"]


def ack_for(key):
    return wait(lambda: (lambda a: a if a and a.get("key") == key else None)(db("GET", "robocar/ack")))


# ---------------------------------------------------------------- tests
tracker()
st = wait(lambda: (lambda s: s if s and s.get("phone", {}).get("gps_valid") else None)(db("GET", "robocar/status")))
check("laptop publishes status to Firebase and has read the tracker's location", st is not None)
check("status has a counter that keeps changing (controller uses it to detect an offline laptop)",
      wait(lambda: db("GET", "robocar/status")["seq"] > st["seq"]) is True)
check("old tracker heading is trusted as true north (no second correction)", st["phone"]["heading_deg"] == 0.0, str(st["phone"]))

car_post()                                          # the car comes online over the local Wi-Fi
k = controller(dict(dest=dict(lat=LAT + 20 * N1, lng=LNG), speed_pct=60, mode="AUTO"))
a = ack_for(k)
check("controller 'Go' through Firebase is acknowledged", a and a["ok"] is True, str(a))
r = car_post()
check("car (LAN) is now driven by the AI: AUTO + FORWARD", r["state"] == "AUTO" and r["cmd"] == "FORWARD", str(r))
check("AUTO speed limit from the app slider (60 %) respected", r["speed"] <= 60, str(r["speed"]))
check("processed commands are deleted from the queue", wait(lambda: not db("GET", "robocar/cmds")) is True)

tracker(heading=90.0)                               # car turned east: goal is 90 deg to the left
time.sleep(0.6)
r = car_post()
check("new tracker heading changes the AI's decision (pivot left)", r["cmd"] == "LEFT" and r["turn_deg"] > 0, str(r))
tracker(heading=0.0)
time.sleep(0.6)

controller(dict(estop=True), ack=False)
check("e-stop through Firebase takes effect within ~1 s",
      wait(lambda: car_post()["state"] == "EMERGENCY_STOP", 3.0) is True)
k = controller(dict(estop_release=True))
ack_for(k)
k = controller(dict(mode="MANUAL"))
a = ack_for(k)
check("back to manual", a["ok"] and a["state"] == "MANUAL", str(a))

controller(dict(manual=dict(cmd="FORWARD", speed_pct=50)), ack=False)
r = wait(lambda: (lambda r: r if r["cmd"] == "FORWARD" else None)(car_post()), 3.0)
check("manual d-pad through Firebase, app slider speed 50 %", r and r["speed"] == 50, str(r))

time.sleep(0.7)
check("manual command via Firebase survives 0.7 s of internet jitter (no stutter)", car_post()["cmd"] == "FORWARD")
time.sleep(0.9)
check("...but the dead-man still stops the car if nothing more arrives", car_post()["cmd"] == "STOP")
controller(dict(manual=dict(cmd="FORWARD", speed_pct=80)), ack=False, age_ms=10000)   # 10 s old: laptop was 'offline'
time.sleep(0.8)
r = car_post()
check("a 10 s old command is dropped, never replayed", r["speed"] != 80, str(r))

k = controller(dict(dest=dict(lat=999, lng=0)))
a = ack_for(k)
check("refusals come back to the app with the reason", a and a["ok"] is False and a["error"] == "bad dest", str(a))

# the laptop going quiet must be visible to the controller: seq stops changing
last = db("GET", "robocar/status")["seq"]
check("(controller-side rule) a changing seq means the laptop is alive", last > 0)
print("ALL FIREBASE TESTS PASSED")
