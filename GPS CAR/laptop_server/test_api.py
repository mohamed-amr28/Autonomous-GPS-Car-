"""Run: python test_api.py   (no hardware: it plays the ESP32, the phone and the app)"""
import os
import tempfile
import time

import server

server.CFG_PATH = os.path.join(tempfile.mkdtemp(), "cfg.json")   # never touch the real config
server.LOG_DIR = tempfile.mkdtemp()
server.CFG.update(heading_offset=0.0, declination=0.0, acc_max=15.0)
c = server.app.test_client()
seq = 0
LAT, LNG = 31.2000, 29.9000
N_1M = 1 / 111320.0                         # one metre of latitude in degrees


def car(**kw):
    global seq
    seq += 1
    base = dict(seq=seq, front_cm=200, left_cm=200, right_cm=200, rear_cm=200, phase="DRIVE",
                battery_pct=90, battery_v=11.8, local_stop=False)
    base.update(kw)
    return c.post("/car/telemetry", json=base).get_json()


def phone(lat=LAT, lng=LNG, heading=0.0, acc=4.0, age=0):
    return c.post("/phone/sensors", json=dict(lat=lat, lng=lng, acc=acc, heading=heading, pos_age_ms=age,
                                              hsrc="test")).get_json()


def ctl(**kw):
    r = c.post("/app/control", json=kw)
    return r.status_code, r.get_json()


def st():
    return c.get("/app/status").get_json()


def check(name, cond, extra=""):
    print(("PASS" if cond else "FAIL"), name, extra)
    assert cond, name


def reset_phone_heading(h):
    p = server.S["phone"]
    p.pop("hs", None)                       # forget the low-pass memory so a new heading applies at once
    return phone(lat=p.get("lat", LAT), lng=p.get("lng", LNG), heading=h)


check("health", c.get("/health").get_json()["ok"])
check("dashboard page served", c.get("/").status_code == 200)
check("phone page served", c.get("/phone").status_code == 200 and b"deviceorientationabsolute" in c.get("/phone").data)

# ---------------------------------------------------------------- low battery
r = car(battery_low=True, battery_v=9.7)
check("low battery -> STOP with the reason", r["cmd"] == "STOP" and "battery low" in r["reason"], r["reason"])
check("low battery shown in status", st()["battery_low"] is True)
car(battery_low=False)

# ---------------------------------------------------------------- MANUAL
r = car()
check("idle manual -> STOP", r["cmd"] == "STOP" and r["state"] == "MANUAL", r["reason"])
ctl(manual=dict(cmd="FORWARD", speed=2))
r = car()
check("manual forward 65%", r["cmd"] == "FORWARD" and r["speed"] == 65, str(r))
ctl(manual=dict(cmd="FORWARD", speed_pct=80))
r = car()
check("manual speed_pct 80 (app slider)", r["cmd"] == "FORWARD" and r["speed"] == 80, str(r))
ctl(manual=dict(cmd="FORWARD", speed_pct=5))
check("speed_pct is clamped to 10..100", car()["speed"] == 10)
ctl(manual=dict(cmd="FORWARD", speed=2))
time.sleep(0.6)
check("manual dead-man expires", car()["cmd"] == "STOP")

# ---------------------------------------------------------------- phone data gate
code, j = ctl(dest=dict(lat=LAT + 20 * N_1M, lng=LNG), mode="AUTO")
check("AUTO refused without phone GPS/compass", code == 409, str(j))
r = phone(acc=40.0)
check("phone fix with 40 m accuracy is rejected", r["gps_valid"] is False)
r = reset_phone_heading(0.0)
phone(heading=0.0)
check("phone fix accepted", st()["phone"]["gps_valid"] and st()["phone"]["heading_deg"] == 0.0)
c.post("/phone/sensors", json=dict(lat=LAT, lon=LNG, accuracy=3.0, speed=0.4, heading=0.0, pos_age_ms=0))
p = st()["phone"]
check("tracker-app field names (lon, accuracy) accepted", p["gps_valid"] and p["acc_m"] == 3.0 and p["speed_ms"] == 0.4 and p["ts_ms"] > 0, str(p))
phone(heading=0.0)
code, _ = ctl(mode="AUTO")
check("enter AUTO", code == 200)

# ---------------------------------------------------------------- AUTO: steering / pivots
r = car()
check("facing the goal, clear -> FORWARD, no steer", r["cmd"] == "FORWARD" and r["steer"] == 0 and r["speed"] > 50, str(r))
reset_phone_heading(10.0)                                       # goal is 10 deg to the left
r = car()
check("small error -> FORWARD with steer LEFT (negative)", r["cmd"] == "FORWARD" and r["steer"] < 0, str(r))
reset_phone_heading(90.0)                                       # facing east, goal north -> 90 deg left
r = car()
check("big error -> pivot LEFT in a measured burst", r["cmd"] == "LEFT" and 10 <= r["turn_deg"] <= 60, str(r))
reset_phone_heading(270.0)
r = car()
check("goal on the right -> pivot RIGHT", r["cmd"] == "RIGHT" and r["turn_deg"] > 0, str(r))
reset_phone_heading(0.0)

# heading offset + declination are applied
ctl(calib=dict(heading_offset=0, declination=90))
reset_phone_heading(0.0)
check("declination is added to the phone heading", st()["phone"]["heading_deg"] == 90.0)
ctl(calib=dict(declination=0, heading_offset=180))
reset_phone_heading(0.0)
check("mount offset is added to the phone heading", st()["phone"]["heading_deg"] == 180.0)
ctl(calib=dict(heading_offset=0))
reset_phone_heading(0.0)
check("calibration saved to file", os.path.exists(server.CFG_PATH))

# ---------------------------------------------------------------- stop-and-scan decisions
r = car(phase="WAIT", front_cm=25, scan=dict(left_cm=150, center_cm=25, right_cm=40))
check("scan: left free -> LEFT 45 deg", r["cmd"] == "LEFT" and r["turn_deg"] == 45, str(r))
check("scan result is shown to the app", st()["last_scan"]["left"] == 150)
r = car(phase="WAIT", front_cm=22, scan=dict(left_cm=40, center_cm=22, right_cm=160))
check("scan: right free, tight (22 cm) -> RIGHT 70 deg", r["cmd"] == "RIGHT" and r["turn_deg"] == 70, str(r))
r = car(phase="WAIT", front_cm=28, scan=dict(left_cm=100, center_cm=28, right_cm=60), left_cm=8)
check("side sensor on the left is almost touching -> go right", r["cmd"] == "RIGHT", str(r))
reset_phone_heading(300.0)                                      # goal ~60 deg to the right of the car's heading
r = car(phase="WAIT", front_cm=28, scan=dict(left_cm=90, center_cm=28, right_cm=85))
check("sides equally free, goal on the right -> RIGHT", r["cmd"] == "RIGHT" and "equal" in r["reason"], str(r))
reset_phone_heading(60.0)                                       # goal 60 deg to the LEFT
r = car(phase="WAIT", front_cm=28, scan=dict(left_cm=90, center_cm=28, right_cm=85))
check("tie + goal on the left -> LEFT", r["cmd"] == "LEFT", str(r))
reset_phone_heading(0.0)
r = car(phase="WAIT", front_cm=28, scan=dict(left_cm=10, center_cm=28, right_cm=12))
check("boxed in -> REVERSE", r["cmd"] == "REVERSE", str(r))
r = car(phase="WAIT", front_cm=15, scan=dict(left_cm=120, center_cm=15, right_cm=120))
check("too close (15 cm) -> REVERSE", r["cmd"] == "REVERSE", str(r))
for ph in ("SCAN", "TURN", "SETTLE", "BACK", "BYPASS"):
    r = car(phase=ph)
    check(f"car busy ({ph}) -> server stays out of the way", r["cmd"] == "STOP" and "busy" in r["reason"])

# ---------------------------------------------------------------- compass must be fresh after a turn
time.sleep(0.35)
phone(heading=0.0)
car(phase="TURN")
car(phase="SETTLE")                                           # TURN -> SETTLE: the car just stopped rotating
r = car(phase="DRIVE")
check("after a turn the OLD compass sample is not trusted", r["cmd"] == "STOP" and "fresh compass" in r["reason"], r["reason"])
time.sleep(0.35)
phone(heading=0.0)                                            # a sample taken after the turn
r = car(phase="DRIVE")
check("a fresh compass sample releases it", r["cmd"] == "FORWARD", str(r))

# ---------------------------------------------------------------- phone problems
time.sleep(0.05)
server.S["phone"]["t_head"] -= 5
r = car()
check("stale phone heading -> STOP (soft)", r["cmd"] == "STOP" and "heading" in r["reason"], r["reason"])
server.S["phone"]["t_pos"] -= 10
r = car()
check("stale phone GPS -> STOP (soft)", r["cmd"] == "STOP" and "GPS" in r["reason"], r["reason"])
phone(heading=0.0)
r = car()
check("phone data back -> AUTO continues by itself", r["cmd"] == "FORWARD", str(r))

# ---------------------------------------------------------------- arrival + return home
phone(lat=LAT + 20 * N_1M - 1 * N_1M)                           # 1 m from the destination
r = car()
check("arrival -> STOP, back to MANUAL", r["cmd"] == "STOP" and st()["event"] == "ARRIVED" and st()["state"] == "MANUAL")
reset_phone_heading(180.0)
code, _ = ctl(mode="RETURN_TO_HOME")
check("enter RETURN_TO_HOME (home = where we started)", code == 200)
r = car()
check("home is south, facing south -> FORWARD", r["cmd"] == "FORWARD" and r["state"] == "RETURN_TO_HOME", str(r))
ctl(mode="MANUAL")

# ---------------------------------------------------------------- e-stop + fail-safe
ctl(estop=True)
r = car()
check("e-stop latched", r["cmd"] == "STOP" and r["estop"] and r["state"] == "EMERGENCY_STOP")
code, _ = ctl(mode="AUTO")
check("no mode change while e-stopped", code == 409)
ctl(estop_release=True)
check("release -> MANUAL", st()["state"] == "MANUAL")

phone(lat=LAT, heading=0.0)
ctl(mode="AUTO")
car()
server.S["last_seen"] -= 5
s = st()
check("car silent 5 s -> FAIL_SAFE", s["state"] == "FAIL_SAFE" and not s["link"]["connected"])
r = car()
check("after reconnect still STOP until the operator acts", r["cmd"] == "STOP" and r["state"] == "FAIL_SAFE")
ctl(mode="MANUAL")
check("operator re-selects MANUAL", st()["state"] == "MANUAL")

# ---------------------------------------------------------------- speed
t0 = time.perf_counter()
for _ in range(50):
    car()
print(f"avg server round trip (incl. CSV log): {(time.perf_counter() - t0) / 50 * 1000:.2f} ms")
print("ALL TESTS PASSED")
