"""
RoboCar AI layer (runs on the laptop).

  1. GPS math      -> distance / bearing / angle error to the target
  2. Decision Tree -> picks the ACTION  (STOP, FORWARD, LEFT, RIGHT, AVOID)
  3. Fuzzy logic   -> picks the SPEED smoothly (0-100 %)
  4. Output rules  -> steer (FORWARD), turn_deg (LEFT/RIGHT) for the car's firmware

Run `python ai_model.py` to train, print accuracy, the learned rules and feature importance.

Obstacle logic (matches the firmware): the car stops by itself, looks 45 deg left and right, and sends the
three distances. We then decide which way to turn. The tree sees  front = distance straight ahead,
left/right = clearance on each side (scan merged with the side sensors).
"""
import math
import os

import joblib
import numpy as np
from sklearn.metrics import classification_report, confusion_matrix
from sklearn.model_selection import train_test_split
from sklearn.tree import DecisionTreeClassifier, export_text

ACTIONS = ["STOP", "FORWARD", "LEFT", "RIGHT", "AVOID"]
FEATURES = ["front_cm", "left_cm", "right_cm", "side_diff", "angle_diff", "dist_m"]
MODEL_PATH = os.path.join(os.path.dirname(os.path.abspath(__file__)), "model.joblib")

MAX_US = 200.0         # the car reports 200 when nothing is heard
ARRIVE_M = 3.0         # minimum arrival radius (server widens it when the phone GPS is poor)
SAFE_FRONT = 20.0      # below this the car is too close -> AVOID (back off)
CAUTION_FRONT = 50.0   # below this -> turn away from the obstacle
SIDE_CLEAR = 25.0      # a side with less room than this is "blocked"
BOXED_CM = 20.0        # both sides tighter than this -> back off and look again
TIE_CM = 15.0          # sides within this of each other are "equally free": turn toward the goal
TURN_DEADBAND = 20.0   # degrees of heading error tolerated while driving straight
KP_STEER = 2.0         # steer % per degree of heading error (FORWARD)
STEER_MAX = 70


# ----------------------------------------------------------------------------
# 1. GPS math
# ----------------------------------------------------------------------------
def haversine_m(lat1, lon1, lat2, lon2):
    r = 6371000.0
    p1, p2 = math.radians(lat1), math.radians(lat2)
    dphi, dl = p2 - p1, math.radians(lon2 - lon1)
    a = math.sin(dphi / 2) ** 2 + math.cos(p1) * math.cos(p2) * math.sin(dl / 2) ** 2
    return 2 * r * math.asin(math.sqrt(a))


def bearing_deg(lat1, lon1, lat2, lon2):
    """Compass bearing 0..360 (0 = North, 90 = East) from point 1 to point 2."""
    p1, p2 = math.radians(lat1), math.radians(lat2)
    dl = math.radians(lon2 - lon1)
    y = math.sin(dl) * math.cos(p2)
    x = math.cos(p1) * math.sin(p2) - math.sin(p1) * math.cos(p2) * math.cos(dl)
    return (math.degrees(math.atan2(y, x)) + 360.0) % 360.0


def angle_diff_deg(target_bearing, heading):
    """Signed error -180..180. Positive = the target is to the RIGHT of where the car faces."""
    return (target_bearing - heading + 180.0) % 360.0 - 180.0


# ----------------------------------------------------------------------------
# 2. Decision Tree
# ----------------------------------------------------------------------------
def teacher(front, left, right, ang, dist):
    """The expert rules the tree learns from. Edit these to change the car's behaviour."""
    if dist < ARRIVE_M:
        return "STOP"
    if front < SAFE_FRONT:
        return "AVOID"
    if front < CAUTION_FRONT:                       # blocked ahead: which way round?
        if max(left, right) < BOXED_CM:
            return "AVOID"                          # boxed in: back off, then look again
        if abs(left - right) < TIE_CM:              # both sides about equally free:
            return "RIGHT" if ang > 0 else "LEFT"   #   go the side the goal is on
        return "LEFT" if left > right else "RIGHT"  # otherwise the freer side
    if abs(ang) > TURN_DEADBAND:                    # clear ahead: align with the goal
        want = "RIGHT" if ang > 0 else "LEFT"
        side_room = right if want == "RIGHT" else left
        return "FORWARD" if side_room < SIDE_CLEAR else want
    return "FORWARD"


def _features(front, left, right, ang, dist):
    return [front, left, right, left - right, ang, dist]


def make_dataset(n=40000, seed=42, noise=True):
    rng = np.random.default_rng(seed)

    def dist_sample(k):
        a, b = rng.uniform(2, MAX_US, k), rng.uniform(2, 100, k)
        return np.where(rng.random(k) < 0.5, a, b)

    front, left, right = dist_sample(n), dist_sample(n), dist_sample(n)
    ang = rng.uniform(-180, 180, n)
    dist = np.where(rng.random(n) < 0.5, rng.uniform(0, 200, n), rng.uniform(0, 15, n))
    y = np.array([teacher(*row) for row in zip(front, left, right, ang, dist)])
    X = np.column_stack([front, left, right, ang, dist])
    if noise:   # label from the clean values, give the tree noisy ones (real sensors jitter)
        X = X + rng.normal(0, [3, 3, 3, 3, 0.1], X.shape)   # arrival itself is deterministic, so goal-distance noise stays small
        X[:, :3] = np.clip(X[:, :3], 2, MAX_US)
        X[:, 4] = np.clip(X[:, 4], 0, None)
    X = np.column_stack([X[:, 0], X[:, 1], X[:, 2], X[:, 1] - X[:, 2], X[:, 3], X[:, 4]])
    return X, y


def train(save=True, verbose=True):
    X, y = make_dataset()
    Xtr, Xte, ytr, yte = train_test_split(X, y, test_size=0.2, random_state=0, stratify=y)
    model = DecisionTreeClassifier(max_depth=10, min_samples_leaf=15, random_state=0)
    model.fit(Xtr, ytr)
    if verbose:
        pred = model.predict(Xte)
        print("=== Test-set report (noisy inputs, clean labels) ===")
        print(classification_report(yte, pred, digits=3))
        print("Confusion matrix, rows=true, cols=pred, order:", [str(c) for c in model.classes_])
        print(confusion_matrix(yte, pred, labels=model.classes_))
        print("\n=== Learned rules (top 4 levels) ===")
        print(export_text(model, feature_names=FEATURES, max_depth=4))
        imp = sorted(zip(FEATURES, model.feature_importances_), key=lambda t: -t[1])
        print("Feature importance:", [(n, round(float(v), 3)) for n, v in imp])
    if save:
        joblib.dump(model, MODEL_PATH)
    return model


def load_model():
    if os.path.exists(MODEL_PATH):
        m = joblib.load(MODEL_PATH)
        if getattr(m, "n_features_in_", len(FEATURES)) == len(FEATURES):
            return m
    return train(save=True, verbose=False)


# ----------------------------------------------------------------------------
# 3. Fuzzy speed controller (Sugeno style, no extra library)
# ----------------------------------------------------------------------------
def _down(x, lo, hi):
    return 1.0 if x <= lo else 0.0 if x >= hi else (hi - x) / (hi - lo)


def _up(x, lo, hi):
    return 0.0 if x <= lo else 1.0 if x >= hi else (x - lo) / (hi - lo)


def _tri(x, a, b, c):
    return max(0.0, min(_up(x, a, b), _down(x, b, c)))


def fuzzy_speed(front_cm, angle_abs, dist_m):
    """Speed 0..100 (%): eases off near obstacles, large heading errors and the goal."""
    near, med, far = _down(front_cm, 25, 60), _tri(front_cm, 40, 90, 160), _up(front_cm, 100, 180)
    small, amed, large = _down(angle_abs, 10, 30), _tri(angle_abs, 15, 45, 90), _up(angle_abs, 60, 120)
    close = _down(dist_m, 3, 10)
    rules = [(near, 25), (min(med, small), 55), (min(far, small), 85), (min(med, amed), 40),
             (min(far, amed), 50), (large, 30), (close, 30)]
    total = sum(w for w, _ in rules)
    return 40.0 if total < 1e-6 else sum(w * z for w, z in rules) / total


# ----------------------------------------------------------------------------
# 4. decide()
# ----------------------------------------------------------------------------
_MODEL = None


def _us(v):
    """None / <=0 / >=200 -> 'nothing in range'."""
    return MAX_US if v is None or v <= 0 or v > MAX_US else float(v)


def avoid_turn_deg(front):
    """How far to rotate to get round an obstacle (the car re-checks afterwards and can repeat)."""
    return 70 if front < 25 else 45


def align_turn_deg(ang):
    """Pivot toward the goal in bursts: 70 % of the error so the car never overshoots a laggy compass."""
    return int(min(60, max(10, 0.7 * abs(ang))))


def decide(inp, target, speed_cap=65, arrive_m=ARRIVE_M, scanned=False):
    """
    inp    : dict(front_cm, left_cm, right_cm, lat, lng, heading_deg, gps_valid)
             (left/right are already the merged scan + side-sensor clearance when a scan exists)
    target : {"lat":.., "lng":..}
    scanned: True only for the packet that carries a stop-and-look scan. Avoidance turns are decided ONLY from a
             scan: while driving, an obstacle just slows the car (fuzzy speed) until its own safety stop triggers the scan.
             (Deciding avoidance turns from a single front reading made the car dither: turn away, turn back, ...)
    Returns dict(cmd, speed, steer, turn_deg, reason, bearing, dist_m, angle_diff, arrived)
    cmd is one of STOP FORWARD REVERSE LEFT RIGHT. steer: -100..100 (FORWARD). turn_deg: >0 means 'rotate exactly this much'.
    """
    global _MODEL
    if _MODEL is None:
        _MODEL = load_model()
    out = dict(cmd="STOP", speed=0, steer=0, turn_deg=0, reason="", bearing=None, dist_m=None,
               angle_diff=None, arrived=False)

    if not inp.get("gps_valid") or inp.get("lat") is None or inp.get("lng") is None:
        out["reason"] = "no valid phone GPS fix"
        return out
    if inp.get("heading_deg") is None:
        out["reason"] = "no phone compass heading"
        return out
    if not target:
        out["reason"] = "no target set"
        return out

    brg = bearing_deg(inp["lat"], inp["lng"], target["lat"], target["lng"])
    dist = haversine_m(inp["lat"], inp["lng"], target["lat"], target["lng"])
    ang = angle_diff_deg(brg, inp["heading_deg"])
    front, left, right = _us(inp.get("front_cm")), _us(inp.get("left_cm")), _us(inp.get("right_cm"))
    out.update(bearing=round(brg, 1), dist_m=round(dist, 1), angle_diff=round(ang, 1))

    if dist < arrive_m:                      # arrival is deterministic, never left to the tree
        out.update(arrived=True, reason="arrived at target")
        return out

    front_tree = front if scanned else max(front, CAUTION_FRONT + 1)
    action = str(_MODEL.predict(np.array([_features(front_tree, left, right, ang, dist)]))[0])
    speed = min(fuzzy_speed(front, abs(ang), dist), speed_cap)

    if action == "STOP":
        out["reason"] = "tree says stop"
    elif action == "AVOID":
        out.update(cmd="REVERSE", speed=int(min(40, speed_cap)),
                   reason=f"too close / boxed in ({front:.0f} cm): backing off")
    elif action == "FORWARD":
        steer = 0 if abs(ang) > 1.5 * TURN_DEADBAND else max(-STEER_MAX, min(STEER_MAX, KP_STEER * ang))
        out.update(cmd="FORWARD", speed=int(speed), steer=int(steer),
                   reason=f"clear path, heading error {ang:+.0f} deg")
    else:  # LEFT / RIGHT
        if front < CAUTION_FRONT:
            side = "left" if action == "LEFT" else "right"
            why = (f"sides about equal, goal is on the {side}" if abs(left - right) < TIE_CM
                   else f"{side} is freer")
            out.update(cmd=action, speed=40, turn_deg=avoid_turn_deg(front),
                       reason=f"obstacle {front:.0f} cm: {why} (L{left:.0f}/R{right:.0f})")
        else:
            out.update(cmd=action, speed=40, turn_deg=align_turn_deg(ang),
                       reason=f"aligning, heading error {ang:+.0f} deg")
    return out


if __name__ == "__main__":
    train(save=True, verbose=True)
    print("\nSaved:", MODEL_PATH)
