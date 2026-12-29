// Fake hardware + fake clock + fake network for host-side behaviour tests of the real firmware modules.
#include <Arduino.h>
#include "config.h"
#include "connection.h"
#include "mock_world.h"

static unsigned long now_us = 0;
unsigned long millis() { return now_us / 1000; }
unsigned long micros() { return (unsigned long)now_us; }
void delay(unsigned long ms) { now_us += ms * 1000; }
void delayMicroseconds(unsigned int us) { now_us += us; }
void advanceMs(unsigned long ms) { now_us += ms * 1000; }
void pinMode(int, int) {}
int digitalRead(int) { return 0; }
int pin_state[64];
void digitalWrite(int p, int v) { pin_state[p] = v; }
int digitalPinToInterrupt(int p) { return p; }
void (*g_isr[64])();
void attachInterrupt(int p, void (*f)(), int) { g_isr[p] = f; }
void noInterrupts() {}
void interrupts() {}
uint32_t pwm_duty[64];
bool ledcAttach(int, int, int) { return true; }
void ledcWrite(int pin, uint32_t duty) { pwm_duty[pin] = duty; }
uint32_t g_mv = 2000;     // what the battery pin reads (mV); the test changes it
uint32_t analogReadMilliVolts(int) { return g_mv; }
SerialT Serial;
void vTaskDelay(int) {}
int xTaskCreatePinnedToCore(void (*)(void *), const char *, int, void *, int, TaskHandle_t *, int) { return 1; }

// ---- world ----
WorldT world;
double servoDeg() {
  double us = pwm_duty[SERVO] * 20000.0 / 65536.0;
  return (us - SERVO_MIN_US) / (SERVO_MAX_US - SERVO_MIN_US) * 180.0 - 90.0 - SERVO_TRIM_DEG;
}
unsigned long pulseIn(int pin, int, unsigned long timeout) {
  double cm = 400;
  if (pin == ECHO_FRONT) cm = world.front(servoDeg());
  else if (pin == ECHO_REAR) cm = world.rear;
  else if (pin == ECHO_LEFT) cm = world.left;
  else if (pin == ECHO_RIGHT) cm = world.right;
  unsigned long us = (unsigned long)(cm * US_US_PER_CM);
  if (us > timeout) { now_us += timeout; return 0; }
  now_us += us;
  return us;
}
// motor outputs as -255..255 (sign from direction pins)
int motorL() { int d = pin_state[IN1] ? 1 : pin_state[IN2] ? -1 : 0; return pwm_duty[ENA] ? d * (int)pwm_duty[ENA] : 0; }
int motorR() { int d = pin_state[IN3] ? 1 : pin_state[IN4] ? -1 : 0; return pwm_duty[ENB] ? d * (int)pwm_duty[ENB] : 0; }

// ---- fake network ----
static Command cmdNow;
static uint32_t nseq = 1;
static unsigned long linkAge = 0;
Telemetry lastPublished;
bool kicked = false;
void netSetup() {}
void netPublish(const Telemetry &t) { lastPublished = t; }
void netKick() { kicked = true; }
bool netGetCommand(Command &c) { c = cmdNow; return c.valid; }
uint32_t netNextSeq() { return nseq; }
unsigned long netLinkAgeMs() { return linkAge; }
bool netWifiUp() { return true; }
void fakeSetLinkAge(unsigned long a) { linkAge = a; }
void fakeReply(const char *state, const char *cmd, int speed, int steer, int turnDeg, bool estop) {
  memset(&cmdNow, 0, sizeof cmdNow);
  cmdNow.valid = true; cmdNow.seq = nseq++;       // each reply answers a newer packet
  strcpy(cmdNow.state, state); strcpy(cmdNow.cmd, cmd);
  cmdNow.speed = speed; cmdNow.steer = steer; cmdNow.turnDeg = turnDeg; cmdNow.ttlMs = 600; cmdNow.estop = estop;
  cmdNow.rxAt = millis(); linkAge = 0;
}
void fakeRefresh() { cmdNow.rxAt = millis(); linkAge = 0; }
