"""
Closed-loop simulator: a virtual car (same phases as the firmware: DRIVE, SCAN, WAIT, TURN, SETTLE, BACK, BYPASS),
a virtual phone (noisy GPS + compass) and round obstacles, all talking to the REAL server.py and ai_model.py.
Use it to tune thresholds and to show in the defence that the AI reaches goals and avoids obstacles.

  python sim_car.py            run the built-in scenarios and print a table
  python sim_car.py --plot     also save sim_<name>.png (needs matplotlib)
"""
import math
import os
import random
import sys
import tempfile
import time as _time
import types

import server

server.CFG_PATH = os.path.join(tempfile.mkdtemp(), "cfg.json")
server.LOG_DIR = tempfile.mkdtemp()
server.CFG.update(heading_offset=0.0, declination=5.0)
LAT0, LNG0 = 31.2000, 29.9000
M_LAT = 111320.0
M_LNG = 111320.0 * math.cos(math.radians(LAT0))

# ---- constants mirroring firmware config.h ----
STOP_FB, SCAN_MS, SETTLE_S, BYPASS_S, BYPASS_V, BACK_S = 30, 1.6, 0.7, 0.9, 0.33, 0.5
TURN_S_PER_DEG, TURN_ERR = 0.009, 0.92          # the real turn is 8 % short: calibration is never perfect
V_MAX, TRACK = 0.5, 0.15                        # m/s at 100 %, wheel track (m)
DT, SEND_EVERY = 0.05, 3                        # 50 ms physics, telemetry every 150 ms


def ll(x, y):
    return LAT0 + y / M_LAT, LNG0 + x / M_LNG


class World:
    def __init__(self, obstacles):
        self.obs = obstacles                    # list of (x, y, radius) in metres

    def ray(self, x, y, hdg_deg, max_m=2.0):
        best = max_m
        for off in (-7, 0, 7):                  # HC-SR04 beam is roughly a 15 degree cone
            a = math.radians(hdg_deg + off)
            dx, dy = math.sin(a), math.cos(a)
            for ox, oy, r in self.obs:
                fx, fy = x - ox, y - oy
                b = fx * dx + fy * dy
                c = fx * fx + fy * fy - r * r
                disc = b * b - c
                if disc >= 0:
                    t = -b - math.sqrt(disc)
                    if 0 < t < best:
                        best = t
        return best


class Sim:
    def __init__(self, world, start, hdg, dest, seed=1, mode="AUTO"):
        random.seed(seed)
        self.w, self.x, self.y, self.h = world, start[0], start[1], hdg
        self.t, self.seq, self.ph, self.ph_t = 0.0, 0, "IDLE", 0.0
        # the server runs on the simulated clock (the sim is much faster than real time)
        server.time = types.SimpleNamespace(time=lambda: 1.0e6 + self.t, perf_counter=_time.perf_counter, sleep=_time.sleep)
        self.reply, self.reply_t, self.accept_seq = None, -9, 0
        self.turn_left, self.turn_dir, self.scan = 0.0, 0, None
        self.scans, self.collisions, self.path, self.pivots = 0, 0, [], 0
        server.S.update(state="MANUAL", estop=False, dest=None, home=None, phone={}, last_seen=0.0, car=None,
                        event=None, last_scan=None)
        server.S["manual"].update(cmd="STOP", speed=2, t=0.0)
        self.c = server.app.test_client()
        self.mode, self.dest = mode, dest
        self.post_phone(first=True)
        self.c.post("/app/control", json=dict(home=dict(lat=ll(*start)[0], lng=ll(*start)[1])))
        self.telemetry()                                   # car comes online
        if dest:
            self.c.post("/app/control", json=dict(dest=dict(lat=ll(*dest)[0], lng=ll(*dest)[1])))
        r = self.c.post("/app/control", json=dict(mode=mode))
        assert r.status_code == 200, r.get_json()

    # ---- sensors ----
    def ranges(self):
        f = lambda a: int(min(self.w.ray(self.x + 0.12 * math.sin(math.radians(self.h)),
                                         self.y + 0.12 * math.cos(math.radians(self.h)), self.h + a), 2.0) * 100)
        return dict(front_cm=f(0), left_cm=f(-90), right_cm=f(90), rear_cm=f(180))

    def post_phone(self, first=False):
        lat, lng = ll(self.x + random.gauss(0, 0.8), self.y + random.gauss(0, 0.8))   # phone GPS noise about 1 m
        raw_head = (self.h - server.CFG["declination"] + random.gauss(0, 3)) % 360    # magnetic heading + 3 deg noise
        if first:
            server.S["phone"].pop("hs", None)
        self.c.post("/phone/sensors", json=dict(lat=lat, lng=lng, acc=4.0, heading=raw_head, pos_age_ms=0))

    def telemetry(self, scan=None):
        self.seq += 1
        body = dict(seq=self.seq, phase=self.ph, battery_pct=90, battery_v=11.8, local_stop=False, **self.ranges())
        if scan:
            body["scan"] = scan
        r = self.c.post("/car/telemetry", json=body).get_json()
        self.reply, self.reply_t = r, self.t
        return r

    # ---- motion ----
    def move(self, v, yaw_dps=0.0):
        a = math.radians(self.h)
        self.x += v * math.sin(a) * DT
        self.y += v * math.cos(a) * DT
        self.h = (self.h + yaw_dps * DT) % 360
        for ox, oy, r in self.w.obs:
            if math.hypot(self.x - ox, self.y - oy) < r + 0.12:
                self.collisions += 1

    def drive_fwd(self, base, steer, rg):
        """Same as the firmware's driveSteer(): server steer + side guard (steer away from close side objects)."""
        g = (45 if rg["left_cm"] < 20 else 0) - (45 if rg["right_cm"] < 20 else 0)
        st = max(-70, min(70, steer + g)) / 100
        vl, vr = base * (1 + min(st, 0)), base * (1 - max(st, 0))
        self.move((vl + vr) / 2, math.degrees((vl - vr) / TRACK))

    def set_ph(self, p):
        self.ph, self.ph_t = p, self.t

    # ---- the firmware's brain, simplified but with the same rules ----
    def step(self):
        self.t += DT
        rg = self.ranges()
        r = self.reply
        fresh = r is not None and self.t - self.reply_t < 0.6 and r["seq"] >= self.accept_seq
        auto = r is not None and r["state"] in ("AUTO", "RETURN_TO_HOME")
        if r is not None and (r["estop"] or r["state"] in ("EMERGENCY_STOP", "FAIL_SAFE")):
            self.set_ph("IDLE")
            return
        ph = self.ph
        if ph in ("IDLE", "DRIVE"):
            if not fresh or r["cmd"] == "STOP":
                self.set_ph("IDLE")
            elif r["cmd"] == "FORWARD":
                if rg["front_cm"] <= STOP_FB:
                    if auto:
                        self.set_ph("SCAN"); self.scans += 1
                    else:
                        self.set_ph("IDLE")
                else:
                    self.drive_fwd(V_MAX * r["speed"] / 100, r["steer"], rg)
                    self.ph = "DRIVE"
            elif r["cmd"] in ("LEFT", "RIGHT") and r["turn_deg"] > 0 and r["seq"] != getattr(self, "last_turn_seq", -1):
                self.last_turn_seq = r["seq"]; self.pivots += 1
                self.turn_dir = -1 if r["cmd"] == "LEFT" else 1
                self.turn_left = r["turn_deg"] * TURN_ERR
                self.bypass_after = False
                self.set_ph("TURN"); self.turn_total = r["turn_deg"] * TURN_S_PER_DEG
        elif ph == "SCAN":
            if self.t - self.ph_t >= SCAN_MS:
                x0, y0 = self.x + 0.12 * math.sin(math.radians(self.h)), self.y + 0.12 * math.cos(math.radians(self.h))
                sc = lambda a: int(min(self.w.ray(x0, y0, self.h + a), 2.0) * 100)
                self.scan = dict(left_cm=sc(-45), center_cm=sc(0), right_cm=sc(45))
                self.set_ph("WAIT")
                self.accept_seq = self.seq + 1
                self.telemetry(self.scan)                    # urgent packet right after the scan
        elif ph == "WAIT":
            if r["seq"] >= self.accept_seq and fresh:
                if r["cmd"] in ("LEFT", "RIGHT") and r["turn_deg"] > 0:
                    self.turn_dir = -1 if r["cmd"] == "LEFT" else 1
                    self.turn_left = r["turn_deg"] * TURN_ERR
                    self.turn_total = r["turn_deg"] * TURN_S_PER_DEG
                    self.bypass_after = True
                    self.last_turn_seq = r["seq"]
                    self.set_ph("TURN")
                elif r["cmd"] == "REVERSE":
                    self.set_ph("BACK")
            elif self.t - self.ph_t > 3.0:
                self.set_ph("BLOCKED")
        elif ph == "TURN":
            rate = self.turn_left / max(self.turn_total, 1e-3)
            self.h = (self.h + self.turn_dir * rate * DT) % 360
            if self.t - self.ph_t >= self.turn_total:
                self.set_ph("SETTLE")
        elif ph == "SETTLE":
            if self.t - self.ph_t >= SETTLE_S:
                if self.bypass_after:
                    self.set_ph("BYPASS")
                else:
                    self.accept_seq = self.seq + 1; self.set_ph("DRIVE")
        elif ph == "BACK":
            if self.t - self.ph_t >= BACK_S or rg["rear_cm"] <= 25:
                self.set_ph("SCAN"); self.scans += 1
            else:
                self.move(-0.3)
        elif ph == "BYPASS":
            if rg["front_cm"] <= STOP_FB:
                self.set_ph("SCAN"); self.scans += 1
            elif self.t - self.ph_t >= BYPASS_S:
                self.accept_seq = self.seq + 1; self.set_ph("DRIVE")
            else:
                self.drive_fwd(BYPASS_V, 0, rg)
        elif ph == "BLOCKED":
            if self.t - self.ph_t >= 2.5:
                self.set_ph("SCAN")

    def run(self, max_s=400):
        n = 0
        while self.t < max_s:
            self.step()
            n += 1
            if n % SEND_EVERY == 0 and self.ph not in ("WAIT",):
                self.post_phone(); self.telemetry()
            elif n % SEND_EVERY == 0:
                self.post_phone(); self.telemetry(self.scan)
            if n % 10 == 0:
                self.path.append((self.x, self.y))
            if server.S["event"] == "ARRIVED":
                return True
        return False


SCENARIOS = {
    "open field, goal 25 m north (start facing east)": dict(obs=[], start=(0, 0), hdg=90, dest=(0, 25)),
    "one obstacle (0.4 m radius) on the path": dict(obs=[(0, 10, 0.4)], start=(0, 0), hdg=0, dest=(0, 25)),
    "two obstacles, staggered": dict(obs=[(0, 8, 0.4), (-0.7, 14, 0.4)], start=(0, 0), hdg=0, dest=(0, 25)),
    "obstacle next to the goal approach": dict(obs=[(1.5, 20, 0.5), (0, 12, 0.3)], start=(0, 0), hdg=0, dest=(2, 25)),
    "goal behind the car (180 deg turn needed)": dict(obs=[], start=(0, 0), hdg=180, dest=(10, 20)),
}


def main():
    plot = "--plot" in sys.argv
    print(f"{'scenario':52s} {'arrived':8s} {'time':>7s} {'scans':>5s} {'pivots':>6s} {'collisions':>10s}")
    ok_all = True
    for i, (name, sc) in enumerate(SCENARIOS.items()):
        s = Sim(World(sc["obs"]), sc["start"], sc["hdg"], sc["dest"], seed=i + 1)
        arrived = s.run()
        col = s.collisions
        ok_all &= arrived and col == 0
        print(f"{name:52s} {str(arrived):8s} {s.t:6.0f}s {s.scans:5d} {s.pivots:6d} {col:10d}")
        if plot:
            import matplotlib
            matplotlib.use("Agg")
            import matplotlib.pyplot as plt
            fig, ax = plt.subplots(figsize=(4, 7))
            ax.plot(*zip(*s.path), "-", lw=1)
            for ox, oy, r in sc["obs"]:
                ax.add_patch(plt.Circle((ox, oy), r, color="r"))
            ax.plot(*sc["dest"], "g*", ms=14)
            ax.set_aspect("equal"); ax.set_title(name, fontsize=8)
            fig.savefig(f"sim_{i + 1}.png", dpi=110, bbox_inches="tight")
    print("\nALL SCENARIOS PASSED" if ok_all else "\nSOME SCENARIOS FAILED")
    return 0 if ok_all else 1


if __name__ == "__main__":
    sys.exit(main())
