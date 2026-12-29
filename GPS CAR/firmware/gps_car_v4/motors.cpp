// motors.cpp - L298N driver + optional encoder sync ("electronic differential").
// Idea: the wheel with the bigger command is the MASTER. The other wheel (SLAVE) must cover
// ratio = |slave cmd| / |master cmd| of the master's ticks. If it falls behind, its power is raised a little,
// if it runs ahead, lowered. Comparing ticks (positions) instead of speeds has no quantisation problem
// and removes drift completely when both wheels are commanded the same.
#include <Arduino.h>
#include "config.h"
#include "motors.h"
#include "encoders.h"

static int tgtL = 0, tgtR = 0;
static float refRatio = -1;
static bool syncOn = true;
#if USE_ENCODERS
static long refL = 0, refR = 0;             // encoder positions when the current sync run began
static int refMaster = 0;                   // 1 = left master, 2 = right master
static unsigned long lastSync = 0;
#endif

static int sgn(int v) { return v > 0 ? 1 : (v < 0 ? -1 : 0); }

// one side: en = speed pin, a/b = direction pins
static void setSide(int en, int a, int b, int s) {
  s = constrain(s, -255, 255);
  digitalWrite(a, s > 0);
  digitalWrite(b, s < 0);
  ledcWrite(en, s == 0 ? 0 : map(abs(s), 0, 255, MOTOR_MIN, 255));
}

// l / r are LOGICAL sides (the car's left and right wheels). Trim, polarity and channel swap are applied here,
// so everything above this function never has to care how the L298N is wired.
static void apply(int l, int r) {
  l = constrain((int)lroundf(l * MOTOR_TRIM_L), -255, 255);
  r = constrain((int)lroundf(r * MOTOR_TRIM_R), -255, 255);
  if (MOTOR_INVERT_LEFT) l = -l;
  if (MOTOR_INVERT_RIGHT) r = -r;
  if (MOTOR_SWAP_SIDES) { setSide(ENA, IN1, IN2, r); setSide(ENB, IN3, IN4, l); }   // left wheels are on channel B
  else                  { setSide(ENA, IN1, IN2, l); setSide(ENB, IN3, IN4, r); }
}

void motorsSetup() {
  pinMode(IN1, OUTPUT); pinMode(IN2, OUTPUT);
  pinMode(IN3, OUTPUT); pinMode(IN4, OUTPUT);
  ledcAttach(ENA, PWM_HZ, PWM_BITS);
  ledcAttach(ENB, PWM_HZ, PWM_BITS);
  stopCar();
}

void drive(int l, int r) {
  l = constrain(l, -255, 255);
  r = constrain(r, -255, 255);
  bool flip = sgn(l) != sgn(tgtL) || sgn(r) != sgn(tgtR);
  if (flip) refRatio = -1;                  // new direction: start a new sync run
  tgtL = l; tgtR = r;
  encodersSetDir(sgn(l), sgn(r));
  if (!USE_ENCODERS || !syncOn || flip || (l == 0 && r == 0)) apply(l, r);   // with encoders, motorsUpdate() applies the rest
}

void stopCar() { drive(0, 0); }

void motorsSync(bool on) { syncOn = on; refRatio = -1; if (!on) apply(tgtL, tgtR); }

void motorsUpdate() {
#if USE_ENCODERS
  if (!syncOn || millis() - lastSync < SYNC_MS) return;
  lastSync = millis();
  int aL = abs(tgtL), aR = abs(tgtR);
  if (aL == 0 && aR == 0) { refRatio = -1; return; }
  int master = (aL >= aR) ? 1 : 2;
  int aM = master == 1 ? aL : aR, aS = master == 1 ? aR : aL;
  float ratio = (float)aS / aM;
  if (refRatio < 0 || master != refMaster || fabsf(ratio - refRatio) > 0.05f) {   // command changed: restart
    refRatio = ratio; refMaster = master; refL = encTicksL(); refR = encTicksR();
  }
  long dM = labs((master == 1 ? encTicksL() - refL : encTicksR() - refR));
  long dS = labs((master == 1 ? encTicksR() - refR : encTicksL() - refL));
  float err = dM * refRatio - dS;                          // ticks the slave is behind (+) or ahead (-)
  float corr = constrain(SYNC_KP * err, -SYNC_MAX, SYNC_MAX);
  int uS = constrain((int)lroundf(aS * (1.0f + corr)), 0, 255);
  int sL = master == 1 ? aL : uS, sR = master == 1 ? uS : aR;
  apply(sgn(tgtL) * sL, sgn(tgtR) * sR);
#endif
}
