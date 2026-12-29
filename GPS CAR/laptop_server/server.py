"""
RoboCar laptop server.   python server.py

  HTTP  :5000  ESP32 + curl + tests          (the ESP32 cannot do HTTPS cheaply)
  HTTPS :5443  phones (browser GPS/compass only work on https)   -> accept the certificate warning once

  ESP32  POST /car/telemetry   sensors + phase (+ scan)  ->  command
  Phone  POST /phone/sensors   GPS + compass heading (page /phone, open it on the phone mounted on the car)
  App    POST /app/control     mode, manual drive, destination, e-stop, calibration
  App    GET  /app/status      everything the UI needs
  Page   GET  /                dashboard (works as a test app)      GET /phone  sensor page      GET /health  ping

States: MANUAL, AUTO, RETURN_TO_HOME, EMERGENCY_STOP, FAIL_SAFE
"""
import csv
import json
import math
import os
import socket
import ssl
import threading
import time
from datetime import datetime, timezone

from flask import Flask, jsonify, request, send_from_directory

import ai_model as ai

HERE = os.path.dirname(os.path.abspath(__file__))
app = Flask(__name__, static_folder=os.path.join(HERE, "static"), static_url_path="/static")
LOCK = threading.Lock()

HTTP_PORT, HTTPS_PORT, DISCOVERY_PORT = 5000, 5443, 5005
STALE_MS = 2000            # no telemetry from the car for this long -> FAIL_SAFE (latched)
CMD_TTL_MS = 600           # the car stops if no newer command arrives within this time
MANUAL_TTL_S = 0.5         # the app must keep re-sending a manual command (dead-man)
MANUAL_TTL_FIREBASE_S = 1.2  # through the internet commands arrive with jitter; releasing a button still sends an explicit STOP
GPS_MAX_AGE_S = 3.0        # phone position older than this = no fix
HEAD_MAX_AGE_S = 1.5       # phone heading older than this = no heading
SPEED_LEVELS = {1: 40, 2: 65, 3: 90}
MANUAL_CMDS = {"FORWARD", "REVERSE", "LEFT", "RIGHT", "STOP"}
BUSY_PHASES = {"SCAN", "TURN", "SETTLE", "BACK", "BYPASS"}   # the car is running its own local manoeuvre
LOG_DIR = os.path.join(HERE, "logs")
CFG_PATH = os.path.join(HERE, "server_config.json")

CFG = dict(
    heading_offset=0.0,    # [CALIBRATE] degrees: phone mounting rotation (phone top edge vs car front)
    declination=5.0,       # [CALIBRATE] magnetic declination east of true north (Alexandria about +5)
    acc_max=15.0,          # reject phone fixes worse than this many metres
    cruise_mps=0.4,        # [CALIBRATE] real ground speed at "medium", only used for the ETA
)
try:
    CFG.update(json.load(open(CFG_PATH)))
except Exception:
    pass

S = dict(
    state="MANUAL", estop=False, dest=None, home=None,
    manual=dict(cmd="STOP", speed=2, t=0.0), speed_pct=65,    # speed_pct: manual speed AND the AUTO speed limit (10..100)
    car=None, last_seen=0.0, last_cmd=dict(cmd="STOP", speed=0, steer=0, turn_deg=0, reason="boot"),
    phone=dict(), last_scan=None, infer_ms=0.0, event=None, nav={}, turn_end=None,
)


# ---------------------------------------------------------------- helpers
def _valid_latlng(p):
    try:
        return -90 <= float(p["lat"]) <= 90 and -180 <= float(p["lng"]) <= 180
    except (TypeError, KeyError, ValueError):
        return False


def _num(v, default=None):
    try:
        return float(v)
    except (TypeError, ValueError):
        return default


def _link_ok(now):
    return S["last_seen"] > 0 and (now - S["last_seen"]) * 1000 <= STALE_MS


def _check_link(now):
    if S["last_seen"] > 0 and not _link_ok(now) and S["state"] not in ("EMERGENCY_STOP", "FAIL_SAFE"):
        S["state"], S["event"] = "FAIL_SAFE", "LINK_LOST"


def _pose(now):
    """Position + true heading of the car, from the phone mounted on it."""
    p = S["phone"]
    slow = p.get("src") == "firebase"             # through the internet: allow older samples
    gps_ok = (p.get("t_pos") is not None and now - p["t_pos"] <= (6.0 if slow else GPS_MAX_AGE_S)
              and (p.get("acc") is None or p["acc"] <= CFG["acc_max"]))
    head_ok = p.get("t_head") is not None and now - p["t_head"] <= (4.0 if slow else HEAD_MAX_AGE_S)
    heading = None
    if head_ok:
        heading = p["head"] % 360.0 if p.get("true") else (p["head"] + CFG["heading_offset"] + CFG["declination"]) % 360.0
    return dict(lat=p.get("lat") if gps_ok else None, lng=p.get("lng") if gps_ok else None,
                gps_valid=gps_ok, heading_deg=heading, acc=p.get("acc"),
                gps_age_s=None if p.get("t_pos") is None else now - p["t_pos"],
                head_age_s=None if p.get("t_head") is None else now - p["t_head"])


def _log(row):
    os.makedirs(LOG_DIR, exist_ok=True)
    path = os.path.join(LOG_DIR, f"telemetry_{datetime.now():%Y%m%d}.csv")
    new = not os.path.exists(path)
    with open(path, "a", newline="") as f:
        w = csv.DictWriter(f, fieldnames=list(row.keys()))
        if new:
            w.writeheader()
        w.writerow(row)


def _apply_speed(src):
    """speed = level 1/2/3 (40/65/90 %), speed_pct = any value 10..100 (the controller app's slider)."""
    if src.get("speed") in SPEED_LEVELS:
        S["speed_pct"] = SPEED_LEVELS[src["speed"]]
    p = _num(src.get("speed_pct"))
    if p is not None:
        S["speed_pct"] = int(max(10, min(100, p)))


def _stop(reason):
    return dict(cmd="STOP", speed=0, steer=0, turn_deg=0, reason=reason)


def _decide(tel, now):
    st = S["state"]
    if S["estop"] or st == "EMERGENCY_STOP":
        return _stop("emergency stop latched")
    if tel.get("battery_low"):
        return _stop(f"battery low ({tel.get('battery_v')} V): charge or swap the pack")
    if st == "FAIL_SAFE":
        return _stop("fail-safe: re-select a mode to resume")
    if st == "MANUAL":
        m = S["manual"]
        if now - m["t"] > m.get("ttl", MANUAL_TTL_S):
            return _stop("manual idle")
        return dict(cmd=m["cmd"], speed=0 if m["cmd"] == "STOP" else S["speed_pct"],
                    steer=0, turn_deg=0, reason="manual")

    phase = tel.get("phase", "DRIVE")
    if phase in BUSY_PHASES:                          # the car is turning/scanning on its own, do not interfere
        return _stop(f"car busy: {phase}")

    pose = _pose(now)
    te = S.get("turn_end")
    if te:                                            # a heading taken while the car was still turning is useless
        lag = 1.2 if S["phone"].get("src") == "firebase" else 0.3
        if (S["phone"].get("t_head") or 0) < te + lag and now < te + 6.0:
            return _stop("waiting for a fresh compass reading after the turn")
        S["turn_end"] = None
    side_l = _num(tel.get("left_cm"), 200)
    side_r = _num(tel.get("right_cm"), 200)
    front = _num(tel.get("front_cm"), 200)
    scan = tel.get("scan") if phase == "WAIT" else None
    if scan:                                          # decision after a stop-and-look: the scan IS the path clearance
        S["last_scan"] = dict(left=scan.get("left_cm"), center=scan.get("center_cm"),
                              right=scan.get("right_cm"), t=now)
        front = _num(scan.get("center_cm"), front)
        left = min(_num(scan.get("left_cm"), 200), side_l)     # diagonal view AND the sensor beside the wheel
        right = min(_num(scan.get("right_cm"), 200), side_r)
    else:
        left, right = side_l, side_r

    target = S["dest"] if st == "AUTO" else S["home"]
    inp = dict(front_cm=front, left_cm=left, right_cm=right, lat=pose["lat"], lng=pose["lng"],
               heading_deg=pose["heading_deg"], gps_valid=pose["gps_valid"])
    arrive = max(ai.ARRIVE_M, min(6.0, 0.5 * (pose["acc"] or 0.0)))
    t0 = time.perf_counter()
    r = ai.decide(inp, target, speed_cap=S["speed_pct"], arrive_m=arrive, scanned=bool(scan))
    S["infer_ms"] = round((time.perf_counter() - t0) * 1000, 2)
    S["nav"] = r
    if r["arrived"]:
        S["state"], S["event"] = "MANUAL", "ARRIVED"
        S["manual"].update(cmd="STOP", t=0.0)
    return r


# ---------------------------------------------------------------- pages
@app.get("/")
def page_dashboard():
    return send_from_directory(app.static_folder, "dashboard.html")


@app.get("/phone")
def page_phone():
    return send_from_directory(app.static_folder, "phone.html")


@app.get("/health")
def health():
    return jsonify(ok=True, t=time.time())


# ---------------------------------------------------------------- phone sensors
def _ingest_phone(d, now, src="lan", heading_true=False):
    """Store one phone sample (caller holds LOCK). src 'lan' = phone page / tracker app over Wi-Fi,
    'firebase' = tracker app through Firebase. heading_true: the sender already corrected declination + mount offset."""
    p = S["phone"]
    lat, lng = _num(d.get("lat")), _num(d.get("lng", d.get("lon")))
    d.setdefault("acc", d.get("accuracy"))
    if lat is not None and lng is not None and _valid_latlng(dict(lat=lat, lng=lng)):
        p.update(lat=lat, lng=lng, acc=_num(d.get("acc")), speed=_num(d.get("speed")),
                 t_pos=now - max(0.0, (_num(d.get("pos_age_ms"), 0.0) or 0.0) / 1000.0))
    h = _num(d.get("heading"))
    if h is not None:                              # circular low-pass so 359 -> 1 does not jump
        r = math.radians(h)
        a = 0.4 if "hs" in p else 1.0
        p["hs"] = (1 - a) * p.get("hs", 0.0) + a * math.sin(r)
        p["hc"] = (1 - a) * p.get("hc", 0.0) + a * math.cos(r)
        p.update(head=(math.degrees(math.atan2(p["hs"], p["hc"])) + 360.0) % 360.0, t_head=now,
                 hsrc=d.get("hsrc"), true=heading_true)
    p.update(last_post=now, src=src)
    pose = _pose(now)
    if S["home"] is None and pose["gps_valid"]:    # default home = first good fix (override with home / home_here)
        S["home"] = dict(lat=pose["lat"], lng=pose["lng"])
    return pose


@app.post("/phone/sensors")
def phone_sensors():
    d = request.get_json(silent=True)
    if not isinstance(d, dict):
        return jsonify(error="bad json"), 400
    with LOCK:
        pose = _ingest_phone(d, time.time())
    return jsonify(ok=True, gps_valid=pose["gps_valid"], heading_ok=pose["heading_deg"] is not None)


# ---------------------------------------------------------------- car
@app.post("/car/telemetry")
def telemetry():
    tel = request.get_json(silent=True)
    if not isinstance(tel, dict):
        return jsonify(error="bad json"), 400
    now = time.time()
    with LOCK:
        _check_link(now)
        if (S["car"] or {}).get("phase") == "TURN" and tel.get("phase") != "TURN":
            S["turn_end"] = now                        # the car just stopped rotating
        S["car"], S["last_seen"] = tel, now
        res = _decide(tel, now)
        S["last_cmd"] = dict(cmd=res["cmd"], speed=int(res["speed"]), steer=int(res.get("steer", 0)),
                             turn_deg=int(res.get("turn_deg", 0)), reason=res["reason"])
        resp = dict(seq=tel.get("seq"), state=S["state"], cmd=res["cmd"], speed=int(res["speed"]),
                    steer=int(res.get("steer", 0)), turn_deg=int(res.get("turn_deg", 0)),
                    ttl_ms=CMD_TTL_MS, estop=S["estop"], reason=res["reason"])
        pose = _pose(now)
        sc = tel.get("scan") or {}
        _log(dict(ts=datetime.now().isoformat(timespec="milliseconds"), seq=tel.get("seq"), state=S["state"],
                  phase=tel.get("phase"), front=tel.get("front_cm"), left=tel.get("left_cm"),
                  right=tel.get("right_cm"), rear=tel.get("rear_cm"), scan_l=sc.get("left_cm"),
                  scan_c=sc.get("center_cm"), scan_r=sc.get("right_cm"), lat=pose["lat"], lng=pose["lng"],
                  gps_acc=pose["acc"], heading=pose["heading_deg"], battery=tel.get("battery_pct"),
                  local_stop=tel.get("local_stop"), cmd=res["cmd"], speed=int(res["speed"]),
                  steer=int(res.get("steer", 0)), turn_deg=int(res.get("turn_deg", 0)),
                  reason=res["reason"], infer_ms=S["infer_ms"]))
    return jsonify(resp)


# ---------------------------------------------------------------- app
def _j(**kw):
    return kw


def _apply_control(d, now, src="lan"):
    """Apply one control message from an app (LAN handler or Firebase bridge). Returns (reply dict, http code)."""
    r = _apply_control_inner(d, now, src)
    return r if isinstance(r, tuple) else (r, 200)


def _apply_control_inner(d, now, src="lan"):
    with LOCK:
        _check_link(now)
        if d.get("estop"):
            S["estop"], S["state"], S["event"] = True, "EMERGENCY_STOP", "ESTOP"
            return _j(ok=True, state=S["state"])
        if d.get("estop_release"):
            if S["estop"]:
                S["estop"], S["state"] = False, "MANUAL"
                S["manual"]["cmd"] = "STOP"
            return _j(ok=True, state=S["state"])

        if isinstance(d.get("calib"), dict):                    # calibration values, saved to server_config.json
            for k in ("heading_offset", "declination", "acc_max", "cruise_mps"):
                if _num(d["calib"].get(k)) is not None:
                    CFG[k] = _num(d["calib"][k])
            json.dump(CFG, open(CFG_PATH, "w"), indent=1)

        if S["estop"]:
            return _j(error="emergency stop active", state=S["state"]), 409

        pose = _pose(now)
        if d.get("home_here") or d.get("dest_here"):            # use the phone's current position (handy: no map offline)
            if not pose["gps_valid"]:
                return _j(error="phone has no GPS fix"), 409
            here = dict(lat=pose["lat"], lng=pose["lng"])
            if d.get("home_here"):
                S["home"] = here
            if d.get("dest_here"):
                S["dest"] = here
        if "home" in d:
            if not _valid_latlng(d["home"]):
                return _j(error="bad home"), 400
            S["home"] = dict(lat=float(d["home"]["lat"]), lng=float(d["home"]["lng"]))
        if "dest" in d:
            if not _valid_latlng(d["dest"]):
                return _j(error="bad dest"), 400
            S["dest"] = dict(lat=float(d["dest"]["lat"]), lng=float(d["dest"]["lng"]))
        _apply_speed(d)

        mode = d.get("mode")
        if mode:
            if not _link_ok(now):
                return _j(error="car not connected", state=S["state"]), 409
            if mode == "MANUAL" or mode == "STOP":
                S["state"], S["event"] = "MANUAL", None
                S["manual"].update(cmd="STOP", t=0.0)
            elif mode in ("AUTO", "RETURN_TO_HOME"):
                if mode == "AUTO" and not S["dest"]:
                    return _j(error="set dest first"), 409
                if mode == "RETURN_TO_HOME" and not S["home"]:
                    return _j(error="no home set"), 409
                if not pose["gps_valid"] or pose["heading_deg"] is None:
                    return _j(error="phone GPS/compass not ready", state=S["state"]), 409
                S["state"], S["event"] = mode, None
            else:
                return _j(error="unknown mode"), 400

        m = d.get("manual")
        if m and S["state"] == "MANUAL":
            cmd = str(m.get("cmd", "")).upper()
            if cmd not in MANUAL_CMDS:
                return _j(error="bad manual cmd"), 400
            S["manual"].update(cmd=cmd, t=now, ttl=MANUAL_TTL_FIREBASE_S if src == "firebase" else MANUAL_TTL_S)
            _apply_speed(m)
        return _j(ok=True, state=S["state"])


@app.post("/app/control")
def control():
    d = request.get_json(silent=True)
    if not isinstance(d, dict):
        return jsonify(error="bad json"), 400
    body, code = _apply_control(d, time.time())
    return jsonify(body), code



def _status_dict(now):
    with LOCK:
        _check_link(now)
        car, pose = S["car"] or {}, _pose(now)
        nav = {}
        tgt = S["home"] if S["state"] == "RETURN_TO_HOME" else S["dest"]
        if tgt and pose["lat"] is not None:
            dist = ai.haversine_m(pose["lat"], pose["lng"], tgt["lat"], tgt["lng"])
            brg = ai.bearing_deg(pose["lat"], pose["lng"], tgt["lat"], tgt["lng"])
            nav = dict(dist_to_target_m=round(dist, 1), bearing_deg=round(brg, 1),
                       angle_diff_deg=None if pose["heading_deg"] is None
                       else round(ai.angle_diff_deg(brg, pose["heading_deg"]), 1),
                       eta_s=int(dist / max(CFG["cruise_mps"], 0.05)))
        return dict(
            state=S["state"], event=S["event"], phase=car.get("phase"),
            link=dict(connected=_link_ok(now),
                      last_seen_ms=None if not S["last_seen"] else int((now - S["last_seen"]) * 1000)),
            battery_pct=car.get("battery_pct"), battery_v=car.get("battery_v"), battery_low=car.get("battery_low"),
            speed_pct=S["speed_pct"],
            phone=dict(gps_valid=pose["gps_valid"], lat=pose["lat"], lng=pose["lng"], acc_m=pose["acc"],
                       speed_ms=S["phone"].get("speed"),
                       ts_ms=None if S["phone"].get("t_pos") is None else int(S["phone"]["t_pos"] * 1000),
                       heading_deg=None if pose["heading_deg"] is None else round(pose["heading_deg"], 1),
                       gps_age_s=pose["gps_age_s"], head_age_s=pose["head_age_s"]),
            sensors=dict(front=car.get("front_cm"), left=car.get("left_cm"), right=car.get("right_cm"),
                         rear=car.get("rear_cm")),
            last_scan=S["last_scan"], enc=car.get("enc"),
            dest=S["dest"], home=S["home"], nav=nav, last_cmd=S["last_cmd"], infer_ms=S["infer_ms"],
            calib=CFG)


@app.get("/app/status")
def status():
    return jsonify(_status_dict(time.time()))



# ---------------------------------------------------------------- startup
def ensure_cert():
    cert, key = os.path.join(HERE, "cert.pem"), os.path.join(HERE, "key.pem")
    if os.path.exists(cert) and os.path.exists(key):
        return cert, key
    import ipaddress
    from datetime import timedelta
    from cryptography import x509
    from cryptography.hazmat.primitives import hashes, serialization
    from cryptography.hazmat.primitives.asymmetric import rsa
    from cryptography.x509.oid import NameOID
    k = rsa.generate_private_key(public_exponent=65537, key_size=2048)
    name = x509.Name([x509.NameAttribute(NameOID.COMMON_NAME, "robocar-laptop")])
    san = [x509.DNSName("localhost")]
    for ip in {"127.0.0.1", local_ip()}:
        san.append(x509.IPAddress(ipaddress.ip_address(ip)))
    now = datetime.now(timezone.utc)
    c = (x509.CertificateBuilder().subject_name(name).issuer_name(name).public_key(k.public_key())
         .serial_number(x509.random_serial_number()).not_valid_before(now - timedelta(days=1))
         .not_valid_after(now + timedelta(days=825)).add_extension(x509.SubjectAlternativeName(san), False)
         .sign(k, hashes.SHA256()))
    open(key, "wb").write(k.private_bytes(serialization.Encoding.PEM, serialization.PrivateFormat.TraditionalOpenSSL,
                                          serialization.NoEncryption()))
    open(cert, "wb").write(c.public_bytes(serialization.Encoding.PEM))
    return cert, key


def local_ip():
    s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    try:
        s.connect(("10.255.255.255", 1))
        return s.getsockname()[0]
    except OSError:
        return "127.0.0.1"
    finally:
        s.close()


def _ip_towards(host):
    """Our address on the network the asker is on (the laptop may have several)."""
    s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    try:
        s.connect((host, 9))
        return s.getsockname()[0]
    except OSError:
        return local_ip()
    finally:
        s.close()


def discovery_loop():
    """UDP: an app (or the ESP32) broadcasts ROBOCAR_WHO, we answer ROBOCAR:<ip>:<port>. No more typing IPs."""
    s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    s.bind(("0.0.0.0", DISCOVERY_PORT))
    while True:
        data, addr = s.recvfrom(64)
        if data.strip() == b"ROBOCAR_WHO":
            s.sendto(f"ROBOCAR:{_ip_towards(addr[0])}:{HTTP_PORT}".encode(), addr)


def start_firebase(url, root):
    """Join the apps' Firebase database (see firebase_bridge.py)."""
    import firebase_bridge as fb

    def ingest(loc):
        with LOCK:                                    # the tracker app already corrected declination + mount offset
            _ingest_phone(dict(loc), time.time(), src="firebase", heading_true=True)

    br = fb.FirebaseBridge(url, ingest, lambda body: _apply_control(body, time.time(), "firebase"),
                           lambda: _status_dict(time.time()), root=root)
    br.start()
    return br


def main():
    from werkzeug.serving import make_server
    import sys
    ai.load_model()
    args = sys.argv[1:]
    fb_url = os.environ.get("ROBOCAR_FIREBASE")
    if "--firebase" in args:
        fb_url = args[args.index("--firebase") + 1]
    if fb_url is None and "--no-firebase" not in args:
        import firebase_bridge
        fb_url = firebase_bridge.DEFAULT_URL          # the database your apps already use
    ip = local_ip()
    try:
        cert, key = ensure_cert()
        ctx = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
        ctx.load_cert_chain(cert, key)
        https = make_server("0.0.0.0", HTTPS_PORT, app, threaded=True, ssl_context=ctx)
        threading.Thread(target=https.serve_forever, daemon=True).start()
        print(f"Phone sensor page : https://{ip}:{HTTPS_PORT}/phone   (accept the certificate warning once)")
        print(f"Dashboard         : https://{ip}:{HTTPS_PORT}/   or  http://{ip}:{HTTP_PORT}/")
    except Exception as e:      # no cryptography package -> phone sensors will not work, the rest does
        print("HTTPS disabled:", e)
    try:
        threading.Thread(target=discovery_loop, daemon=True).start()
        print(f"Auto-discovery    : UDP {DISCOVERY_PORT} (apps find this laptop by themselves)")
    except OSError as e:
        print("Auto-discovery disabled:", e)
    print(f"ESP32 config.h    : #define SERVER_IP \"{ip}\"   #define SERVER_PORT {HTTP_PORT}")
    if fb_url and "--no-firebase" not in args:
        root = args[args.index("--root") + 1] if "--root" in args else os.environ.get("ROBOCAR_FB_ROOT", "robocar")
        start_firebase(fb_url, root)
        print(f"Firebase relay    : {fb_url}/{root}  (apps -> Firebase -> laptop; needs internet on the laptop)")
    http = make_server("0.0.0.0", HTTP_PORT, app, threaded=True)
    try:
        http.serve_forever()
    except KeyboardInterrupt:
        pass


if __name__ == "__main__":
    main()
