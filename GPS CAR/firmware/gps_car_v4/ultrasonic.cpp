// ultrasonic.cpp - the 4 Trig/Echo pairs
#include <Arduino.h>
#include "config.h"
#include "ultrasonic.h"

static const int trig[4] = {TRIG_FRONT, TRIG_REAR, TRIG_LEFT, TRIG_RIGHT};
static const int echo[4] = {ECHO_FRONT, ECHO_REAR, ECHO_LEFT, ECHO_RIGHT};
static const int offs[4] = {US_OFFSET_FRONT, US_OFFSET_REAR, US_OFFSET_LEFT, US_OFFSET_RIGHT};
static int cm[4] = {FAR_CM, FAR_CM, FAR_CM, FAR_CM};
static int fh[3] = {FAR_CM, FAR_CM, FAR_CM};   // last three front pings
static int fhIdx = 0;
static int rr = 0;                             // which side/rear sensor is next
static bool frontHold = false;                 // servo is looking sideways

void ultrasonicSetup() {
  for (int i = 0; i < 4; i++) {
    pinMode(trig[i], OUTPUT);
    pinMode(echo[i], INPUT);
    digitalWrite(trig[i], LOW);
  }
}

int ultrasonicRead(int i) {
  digitalWrite(trig[i], LOW);
  delayMicroseconds(2);
  digitalWrite(trig[i], HIGH);                         // 10 us pulse
  delayMicroseconds(10);
  digitalWrite(trig[i], LOW);
  unsigned long us = pulseIn(echo[i], HIGH, ECHO_TIMEOUT_US);
  if (us == 0) return FAR_CM;                          // nothing heard
  int v = (int)lroundf(us / US_US_PER_CM) + offs[i];
  return constrain(v, 1, FAR_CM);
}

int ultrasonicMedian(int i, int n) {
  int v[7];
  if (n > 7) n = 7;
  if (n < 1) n = 1;
  for (int k = 0; k < n; k++) {
    v[k] = ultrasonicRead(i);
    if (k < n - 1) delay(12);                          // let the previous echo die out
  }
  for (int a = 1; a < n; a++) {                        // tiny insertion sort
    int x = v[a], b = a - 1;
    while (b >= 0 && v[b] > x) { v[b + 1] = v[b]; b--; }
    v[b + 1] = x;
  }
  return v[n / 2];
}

void ultrasonicUpdate() {
  static unsigned long last = 0;
  if (millis() - last < 10) return;                    // at most every 10 ms
  last = millis();
  if (!frontHold) {
    cm[US_FRONT] = ultrasonicRead(US_FRONT);
    fh[fhIdx] = cm[US_FRONT];
    fhIdx = (fhIdx + 1) % 3;
    delay(2);
  }
  static const int order[3] = {US_REAR, US_LEFT, US_RIGHT};
  cm[order[rr]] = ultrasonicRead(order[rr]);           // one other sensor per loop, never two at once
  rr = (rr + 1) % 3;
}

void ultrasonicFrontHold(bool hold) { frontHold = hold; }

void ultrasonicSeedFront(int cmv) {
  for (int k = 0; k < 3; k++) fh[k] = cmv;
  cm[US_FRONT] = cmv;
}

int frontCm() {
  int a = fh[0], b = fh[1], c = fh[2];
  int med = max(min(a, b), min(max(a, b), c));         // median of three
  int latest = cm[US_FRONT];
  return latest < US_CRITICAL_CM ? latest : med;       // something very close: believe it immediately
}
int rearCm()  { return cm[US_REAR]; }
int leftCm()  { return cm[US_LEFT]; }
int rightCm() { return cm[US_RIGHT]; }
