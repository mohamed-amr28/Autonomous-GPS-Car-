// encoders.cpp - only file that touches the encoder pins. With USE_ENCODERS 0 everything is a stub.
#include <Arduino.h>
#include "config.h"
#include "encoders.h"

#if USE_ENCODERS

static volatile uint32_t cntL = 0, cntR = 0;          // raw edges, written by the interrupts
static volatile uint32_t lastUsL = 0, lastUsR = 0;
static uint32_t doneL = 0, doneR = 0;                 // raw edges already added to the signed position
static long posL = 0, posR = 0;
static int dirL = 0, dirR = 0;
static float tpsL = 0, tpsR = 0;
static uint32_t rateL = 0, rateR = 0;
static unsigned long rateAt = 0;

static void IRAM_ATTR isrL() {
  uint32_t now = micros();
  if (now - lastUsL > ENC_DEBOUNCE_US) { cntL++; lastUsL = now; }
}
static void IRAM_ATTR isrR() {
  uint32_t now = micros();
  if (now - lastUsR > ENC_DEBOUNCE_US) { cntR++; lastUsR = now; }
}

void encodersSetup() {
  pinMode(ENC_L_PIN, INPUT_PULLUP);
  pinMode(ENC_R_PIN, INPUT_PULLUP);
  int mode = ENC_BOTH_EDGES ? CHANGE : RISING;
  attachInterrupt(digitalPinToInterrupt(ENC_L_PIN), isrL, mode);
  attachInterrupt(digitalPinToInterrupt(ENC_R_PIN), isrR, mode);
  rateAt = millis();
}

void encodersSetDir(int l, int r) { dirL = l; dirR = r; }

void encodersUpdate() {
  noInterrupts();
  uint32_t l = cntL, r = cntR;
  interrupts();
  posL += (long)(l - doneL) * dirL;  doneL = l;       // ticks counted while the wheel was not commanded are ignored
  posR += (long)(r - doneR) * dirR;  doneR = r;
  unsigned long now = millis();
  if (now - rateAt >= 100) {                          // speed over a 100 ms window (less quantisation noise)
    float dt = (now - rateAt) / 1000.0f;
    tpsL = 0.5f * tpsL + 0.5f * ((l - rateL) / dt);
    tpsR = 0.5f * tpsR + 0.5f * ((r - rateR) / dt);
    rateL = l; rateR = r; rateAt = now;
  }
}

bool  encodersEnabled() { return true; }
long  encTicksL() { return posL; }
long  encTicksR() { return posR; }
float encTpsL()   { return tpsL; }
float encTpsR()   { return tpsR; }

#else   // ---------------- encoders not installed yet ----------------

void  encodersSetup() {}
void  encodersUpdate() {}
void  encodersSetDir(int, int) {}
bool  encodersEnabled() { return false; }
long  encTicksL() { return 0; }
long  encTicksR() { return 0; }
float encTpsL()   { return 0; }
float encTpsR()   { return 0; }

#endif
