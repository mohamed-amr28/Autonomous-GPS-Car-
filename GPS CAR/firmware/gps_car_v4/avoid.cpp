// avoid.cpp - see avoid.h
#include <Arduino.h>
#include "config.h"
#include "motors.h"
#include "servo.h"
#include "ultrasonic.h"
#include "encoders.h"
#include "battery.h"
#include "connection.h"
#include "avoid.h"

enum Ph { P_IDLE, P_DRIVE, P_SCAN, P_WAIT, P_TURN, P_SETTLE, P_BACK, P_BYPASS, P_BLOCKED };
static const char* const NAMES[] = {"IDLE", "DRIVE", "SCAN", "WAIT", "TURN", "SETTLE", "BACK", "BYPASS", "BLOCKED"};

static Ph ph = P_IDLE;
static unsigned long phAt = 0;           // when this phase started
static int nScans = 0;                   // scans in a row without progress
static bool autoMode = false;            // server state is AUTO or RETURN_TO_HOME
static bool localStop = false;
static uint32_t acceptFrom = 0;          // ignore replies to packets sent before this seq
static uint32_t lastTurnSeq = 0;         // a turn command is executed once

// scan
static int scanSub = 0;
static unsigned long scanAt = 0;
static bool scanValid = false;
static int scanL = FAR_CM, scanC = FAR_CM, scanR = FAR_CM;
static uint32_t scanSeqFrom = 0;
static bool kickPending = false;         // main loop sends the scan packet right after publishing it

// turn
static int turnDir = 0, turnDeg = 0;
static long turnL0 = 0, turnR0 = 0;
static unsigned long turnMs = 0;
static bool afterTurnBypass = false;     // true: avoidance turn -> bypass; false: alignment pivot -> back to DRIVE
static unsigned long settleUntil = 0;

static int pwm(int pct) { return constrain(pct, 0, 100) * 255 / 100; }

static void setPhase(Ph p) { ph = p; phAt = millis(); }

// Side guard: the front sensor only sees straight ahead, but the car body is wider than the beam.
// Something close on the left -> steer right (+), something close on the right -> steer left (-).
static int guardSteer() {
  int g = 0;
  if (leftCm()  < SIDE_GUARD_CM) g += SIDE_GUARD_STEER;
  if (rightCm() < SIDE_GUARD_CM) g -= SIDE_GUARD_STEER;
  return g;
}

// left/right wheel power for a base power and a steer (-100 left .. +100 right), guard included
static void driveSteer(int base, int steer) {
  int st = constrain(steer + guardSteer(), -70, 70), l = base, r = base;
  if (st > 0) r = base * (100 - st) / 100;           // steer right: right side slower
  if (st < 0) l = base * (100 + st) / 100;
  drive(l, r);
}

static void goDrive() {                  // hand control back to the server with a fresh command
  nScans = 0;
  scanValid = false;
  acceptFrom = netNextSeq();
  setPhase(P_DRIVE);
}

static void startScan() {
  stopCar();
  if (++nScans > MAX_SCANS) { setPhase(P_BLOCKED); return; }
  scanValid = false;
  scanSub = 0;
  ultrasonicFrontHold(true);
  setPhase(P_SCAN);
}

static bool runScan() {                  // returns true when finished
  unsigned long now = millis();
  switch (scanSub) {
    case 0: servoTo(-SCAN_ANGLE); scanAt = now; scanSub = 1; break;                       // look left
    case 1:
      if (now - scanAt >= SERVO_SETTLE_MS) {
        scanL = ultrasonicMedian(US_FRONT, SCAN_SAMPLES);
        servoTo(SCAN_ANGLE); scanAt = millis(); scanSub = 2;                              // look right (bigger move)
      }
      break;
    case 2:
      if (now - scanAt >= SERVO_SETTLE_MS + 150) {
        scanR = ultrasonicMedian(US_FRONT, SCAN_SAMPLES);
        servoTo(0); scanAt = millis(); scanSub = 3;                                       // back to straight
      }
      break;
    case 3:
      if (now - scanAt >= SERVO_SETTLE_MS) {
        scanC = ultrasonicMedian(US_FRONT, SCAN_SAMPLES);
        ultrasonicSeedFront(scanC);
        ultrasonicFrontHold(false);
        return true;
      }
      break;
  }
  return false;
}

static void startTurn(int dir, int deg, bool thenBypass) {
  afterTurnBypass = thenBypass;
  turnDir = dir; turnDeg = constrain(deg, 1, 180);
  turnL0 = labs(encTicksL()); turnR0 = labs(encTicksR());
  turnMs = (unsigned long)(turnDeg * TURN_MS_PER_DEG);
  scanValid = false;
  setPhase(P_TURN);
}

void brainStartTurn(int dir, int deg) { startTurn(dir, deg, false); }

static long turnTargetTicks() {
  return lroundf(turnDeg * (TRACK_MM * (float)ENC_PPR / (360.0f * WHEEL_DIAM_MM)) * TURN_FUDGE);
}

static bool runTurn() {                  // true when the turn is finished (or aborted)
  unsigned long ran = millis() - phAt;
  bool blocked = (turnDir < 0 && leftCm() < SIDE_MIN) || (turnDir > 0 && rightCm() < SIDE_MIN);
  bool done = false;
  if (USE_ENCODERS) {
    long dl = labs(encTicksL()) - turnL0, dr = labs(encTicksR()) - turnR0;
    done = (dl + dr) / 2 >= turnTargetTicks() || ran > turnMs * 2 + TURN_TIMEOUT_EXTRA_MS;
  } else {
    done = ran >= turnMs;
  }
  if (blocked || done) { stopCar(); return true; }
  if (turnDir < 0) drive(-TURN_PWM, TURN_PWM);       // left: left wheels back, right wheels forward
  else             drive(TURN_PWM, -TURN_PWM);
  return false;
}

void brainSetup() {
  servoSetup();
  setPhase(P_IDLE);
}

const char* brainPhase() { return NAMES[ph]; }

bool brainTakeKick() { bool k = kickPending; kickPending = false; return k; }

// follow the server's command while in DRIVE / IDLE
static void follow(const Command& c, bool fresh) {
  localStop = false;
  if (!fresh || !strcmp(c.cmd, "STOP")) { stopCar(); if (ph != P_IDLE) setPhase(P_IDLE); return; }
  int base = pwm(c.speed);
  if (!strcmp(c.cmd, "FORWARD")) {
    if (frontCm() <= STOP_FB) {                      // obstacle: stop NOW
      stopCar(); localStop = true;
      if (autoMode) startScan(); else setPhase(P_IDLE);
      return;
    }
    driveSteer(base, c.steer);
    if (ph != P_DRIVE) setPhase(P_DRIVE);
  } else if (!strcmp(c.cmd, "REVERSE")) {
    if (rearCm() <= STOP_REAR) { stopCar(); localStop = true; setPhase(P_IDLE); return; }
    drive(-base, -base);
    if (ph != P_DRIVE) setPhase(P_DRIVE);
  } else if (!strcmp(c.cmd, "LEFT") || !strcmp(c.cmd, "RIGHT")) {
    int dir = c.cmd[0] == 'L' ? -1 : 1;
    if (c.turnDeg > 0) {                             // measured pivot: do it once, then stand still and let the compass settle
      if (c.seq != lastTurnSeq) { lastTurnSeq = c.seq; startTurn(dir, c.turnDeg, false); }
      return;
    }
    if ((dir < 0 && leftCm() < SIDE_MIN) || (dir > 0 && rightCm() < SIDE_MIN)) { stopCar(); localStop = true; setPhase(P_IDLE); return; }
    drive(dir < 0 ? -base : base, dir < 0 ? base : -base);   // manual: keep spinning while commands keep coming
    if (ph != P_DRIVE) setPhase(P_DRIVE);
  } else {
    stopCar();
  }
}

void brainUpdate() {
  Command c;
  bool have = netGetCommand(c);
  unsigned long now = millis();
  autoMode = have && (c.state[0] == 'A' || c.state[0] == 'R');   // AUTO or RETURN_TO_HOME

  // ---- 1. absolute safety: e-stop and lost link beat everything ----
  bool linkLost = netLinkAgeMs() > LINK_LOST_MS;
  bool lowBat = LOW_BATT_STOP && batteryLow();                          // protects the cells; also stops brown-outs
  if (!have || linkLost || lowBat || c.estop || c.state[0] == 'E' || c.state[0] == 'F') {   // EMERGENCY_STOP / FAIL_SAFE
    stopCar();
    if (ph == P_SCAN) { servoTo(0); ultrasonicFrontHold(false); }
    if (ph != P_IDLE) setPhase(P_IDLE);
    nScans = 0; scanValid = false;
    return;
  }

  bool fresh = (now - c.rxAt) < (unsigned long)c.ttlMs && c.seq >= acceptFrom;

  switch (ph) {
    case P_IDLE:
    case P_DRIVE:
      follow(c, fresh);
      break;

    case P_SCAN:
      if (runScan()) {
        scanValid = true;
        scanSeqFrom = netNextSeq();
        kickPending = true;
        setPhase(P_WAIT);
      }
      break;

    case P_WAIT:
      stopCar();
      if (!autoMode) { scanValid = false; setPhase(P_IDLE); break; }
      if (c.seq >= scanSeqFrom && now - c.rxAt < (unsigned long)c.ttlMs) {
        if ((!strcmp(c.cmd, "LEFT") || !strcmp(c.cmd, "RIGHT")) && c.turnDeg > 0) {
          lastTurnSeq = c.seq;
          startTurn(c.cmd[0] == 'L' ? -1 : 1, c.turnDeg, true);
          break;
        }
        if (!strcmp(c.cmd, "REVERSE")) { scanValid = false; setPhase(P_BACK); break; }
      }
      if (now - phAt > DECISION_TIMEOUT_MS) setPhase(P_BLOCKED);
      break;

    case P_TURN:
      if (runTurn()) { settleUntil = millis() + SETTLE_MS; setPhase(P_SETTLE); }
      break;

    case P_SETTLE:
      stopCar();
      if (now >= settleUntil) {
        if (afterTurnBypass) setPhase(P_BYPASS);
        else goDrive();
      }
      break;

    case P_BACK:
      if (rearCm() <= STOP_REAR || now - phAt >= BACK_MS) { stopCar(); startScan(); }
      else drive(-BACK_PWM, -BACK_PWM);
      break;

    case P_BYPASS:
      if (frontCm() <= STOP_FB) { stopCar(); startScan(); }
      else if (now - phAt >= BYPASS_MS) { stopCar(); goDrive(); }
      else driveSteer(BYPASS_PWM, 0);
      break;

    case P_BLOCKED:
      stopCar();
      if (!autoMode) { setPhase(P_IDLE); break; }
      if (now - phAt >= BLOCKED_RETRY_MS) {
        nScans = 0;
        if (frontCm() > STOP_FB + 10) goDrive(); else startScan();
      }
      break;
  }
}

void brainFill(Telemetry& t) {
  memset(&t, 0, sizeof t);
  t.front = frontCm(); t.left = leftCm(); t.right = rightCm(); t.rear = rearCm();
  t.hasScan = scanValid; t.scanL = scanL; t.scanC = scanC; t.scanR = scanR;
  strncpy(t.phase, NAMES[ph], sizeof t.phase - 1);
  t.batV = batteryVolts(); t.batPct = batteryPercent(); t.batLow = batteryLow();
  t.encL = encTicksL(); t.encR = encTicksR(); t.tpsL = encTpsL(); t.tpsR = encTpsR();
  t.localStop = localStop;
}
