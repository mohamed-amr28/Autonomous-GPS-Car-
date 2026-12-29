// console.cpp - bench calibration helpers. Wheels OFF the ground unless the test says otherwise.
#include <Arduino.h>
#include "config.h"
#include "motors.h"
#include "servo.h"
#include "ultrasonic.h"
#include "encoders.h"
#include "battery.h"
#include "connection.h"
#include "avoid.h"
#include "console.h"

static char line[24];
static int  lineLen = 0;
static float lastTurnDeg = 180;

void consoleHelp() {
  Serial.println(F("--- console ---"));
  Serial.println(F("u        live ultrasonic distances (any key stops)"));
  Serial.println(F("d<cm>    sensor offsets: put a wall at <cm> in front of ALL four sensors, e.g. d30"));
  Serial.println(F("s        servo test: left, centre, right"));
  Serial.println(F("e        live encoder ticks (turn wheels by hand: ticks per revolution = ENC_PPR)"));
  Serial.println(F("m        motor trim test: both sides full for 2 s, WHEELS OFF GROUND, prints tick ratio"));
  Serial.println(F("t        turn test: 180 deg left with current constants"));
  Serial.println(F("a<deg>   after 't': the real angle you measured, e.g. a150 -> prints the corrected constant"));
  Serial.println(F("v<volt>  battery: multimeter reading, e.g. v11.80 -> prints the corrected DIV_RATIO"));
  Serial.println(F("w        WHICH WHEEL IS WHICH: left side alone, right side alone, then the app's LEFT command (wheels OFF the ground)"));
  Serial.println(F("x        stop motors"));
}

static bool keyPressed() { return Serial.available() > 0; }
static void eatKeys() { while (Serial.available()) Serial.read(); }

static void liveUltrasonic() {
  eatKeys();
  while (!keyPressed()) {
    ultrasonicUpdate();
    Serial.printf("F=%3d R=%3d L=%3d  Rear=%3d cm\n", frontCm(), rightCm(), leftCm(), rearCm());
    delay(200);
  }
  eatKeys();
}

static void offsetCal(int known) {
  const char* nm[4] = {"FRONT", "REAR", "LEFT", "RIGHT"};
  Serial.printf("Known distance %d cm. Put offsets into config.h:\n", known);
  for (int i = 0; i < 4; i++) {
    int v = ultrasonicMedian(i, 7);
    Serial.printf("  US_OFFSET_%-5s reads %3d  -> set to %d (current offset is already included)\n", nm[i], v, (int)(known - v) + (i == 0 ? US_OFFSET_FRONT : i == 1 ? US_OFFSET_REAR : i == 2 ? US_OFFSET_LEFT : US_OFFSET_RIGHT));
  }
}

static void wheelTest() {
  Serial.println(F("WHEELS OFF THE GROUND. Look at the car from BEHIND. Watch the TOP of each wheel."));
  Serial.println(F("1) LEFT side alone, forward, 2 s ..."));
  drive(200, 0); delay(2000); stopCar(); delay(1500);
  Serial.println(F("2) RIGHT side alone, forward, 2 s ..."));
  drive(0, 200); delay(2000); stopCar(); delay(1500);
  Serial.println(F("3) What the app's LEFT button does: left wheels BACKWARD + right wheels FORWARD, 2 s ..."));
  drive(-170, 170); delay(2000); stopCar();
  Serial.println(F("Expected: step 1 = only the LEFT wheels turn, tops move toward the FRONT; step 2 = only the RIGHT wheels, tops toward the front;"));
  Serial.println(F("step 3 = left wheels backward, right wheels forward (the car would turn LEFT on the floor)."));
  Serial.println(F("If step 1 moved the RIGHT wheels (and step 2 the left)  -> MOTOR_SWAP_SIDES 1"));
  Serial.println(F("If a side turned BACKWARD in step 1/2 (tops toward the back) -> MOTOR_INVERT_LEFT 1 / MOTOR_INVERT_RIGHT 1 for that side"));
  Serial.println(F("If both are swapped AND everything is backward, set SWAP and both INVERT. Re-run 'w' after each change until all three steps match."));
}

static void servoTest() {
  int a[4] = {-SCAN_ANGLE, 0, SCAN_ANGLE, 0};
  const char* nm[4] = {"LEFT (must look left!)", "CENTRE (must look dead ahead)", "RIGHT (must look right!)", "CENTRE"};
  for (int i = 0; i < 4; i++) { Serial.printf("servo %s\n", nm[i]); servoTo(a[i]); delay(1200); }
  Serial.println(F("If left/right are swapped set SERVO_INVERT 1. If centre is crooked change SERVO_TRIM_DEG."));
}

static void liveEncoders() {
  eatKeys();
  encodersSetDir(1, 1);
  long l0 = encTicksL(), r0 = encTicksR();
  Serial.println(F("Turn each wheel exactly ONE revolution by hand, read the ticks. Any key = stop."));
  while (!keyPressed()) {
    encodersUpdate();
    Serial.printf("L=%ld  R=%ld ticks\n", encTicksL() - l0, encTicksR() - r0);
    delay(300);
  }
  encodersSetDir(0, 0);
  eatKeys();
}

static void motorTrimTest() {
  Serial.println(F("Motor test: 2 s, both sides 220. Wheels off the ground!"));
  motorsSync(false);
  long l0 = encTicksL(), r0 = encTicksR();
  drive(220, 220);
  unsigned long t0 = millis();
  while (millis() - t0 < 2000) { encodersUpdate(); delay(5); }
  stopCar();
  motorsSync(true);
  long dl = labs(encTicksL() - l0), dr = labs(encTicksR() - r0);
  if (!encodersEnabled() || dl == 0 || dr == 0) { Serial.println(F("No encoder ticks: watch the car on the floor instead and adjust MOTOR_TRIM_L / MOTOR_TRIM_R until it drives straight.")); return; }
  Serial.printf("ticks L=%ld R=%ld\n", dl, dr);
  if (dl > dr) Serial.printf("Left is faster: MOTOR_TRIM_L %.3f  MOTOR_TRIM_R 1.000\n", (float)dr / dl);
  else         Serial.printf("Right is faster: MOTOR_TRIM_L 1.000  MOTOR_TRIM_R %.3f\n", (float)dl / dr);
  Serial.println(F("(With USE_ENCODERS 1 the sync corrects this by itself; the trim just gives it a good starting point.)"));
}

static void turnTest() {
  Serial.println(F("Turn test on the floor: 180 deg left. Mark the car's heading, then measure the real angle and type a<deg>."));
  brainStartTurn(-1, 180);
  unsigned long t0 = millis();
  while (strcmp(brainPhase(), "TURN") == 0 && millis() - t0 < 8000) {
    encodersUpdate(); brainUpdate(); motorsUpdate(); delay(5);
  }
  stopCar();
  lastTurnDeg = 180;
  Serial.println(F("done. Type a<real angle in degrees>."));
}

static void turnCorrection(float real) {
  if (real < 10) { Serial.println(F("angle too small")); return; }
  float k = lastTurnDeg / real;
  if (USE_ENCODERS) Serial.printf("set TURN_FUDGE to %.2f (now %.2f)\n", TURN_FUDGE * k, (float)TURN_FUDGE);
  else              Serial.printf("set TURN_MS_PER_DEG to %.2f (now %.2f)\n", TURN_MS_PER_DEG * k, (float)TURN_MS_PER_DEG);
}

static void run(const char* s) {
  switch (s[0]) {
    case 'h': consoleHelp(); break;
    case 'u': liveUltrasonic(); break;
    case 'd': offsetCal(atoi(s + 1)); break;
    case 's': servoTest(); break;
    case 'w': wheelTest(); break;
    case 'e': liveEncoders(); break;
    case 'm': motorTrimTest(); break;
    case 't': turnTest(); break;
    case 'a': turnCorrection(atof(s + 1)); break;
    case 'v': { float m = atof(s + 1); if (m > 1) Serial.printf("set DIV_RATIO to %.3f (now %.3f)\n", DIV_RATIO * m / batteryVolts(), (float)DIV_RATIO); break; }
    case 'x': stopCar(); Serial.println(F("stopped")); break;
  }
}

void consoleUpdate() {
  while (Serial.available()) {
    char ch = Serial.read();
    if (ch == '\n' || ch == '\r') {
      if (lineLen) { line[lineLen] = 0; run(line); lineLen = 0; }
    } else if (lineLen < (int)sizeof(line) - 1) line[lineLen++] = ch;
  }
}

void consoleHeartbeat() {
  static unsigned long last = 0;
  if (millis() - last < 1000) return;
  last = millis();
  Command c;
  netGetCommand(c);
  Serial.printf("%-7s | F%3d L%3d R%3d B%3d | wifi=%d link=%lums | srv: %s %s spd%d steer%d | bat %.1fV %d%%%s\n",
                brainPhase(), frontCm(), leftCm(), rightCm(), rearCm(),
                netWifiUp(), netLinkAgeMs() > 99999 ? 99999UL : netLinkAgeMs(),
                c.state, c.cmd, c.speed, c.steer, batteryVolts(), batteryPercent(), batteryLow() ? "  LOW BATTERY - car will not drive" : "");
}
