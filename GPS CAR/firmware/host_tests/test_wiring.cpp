// Wiring flags in motors.cpp: logical LEFT/RIGHT must reach the right L298N channel with the right polarity.
#include <Arduino.h>
#include "config.h"
#include "motors.h"
#include "mock_world.h"
extern uint32_t pwm_duty[64]; extern int pin_state[64];
static int fails = 0;
#define CHECK(n, c) do { bool ok_ = (c); printf("%s  %s\n", ok_ ? "PASS" : "FAIL", n); if (!ok_) fails++; } while (0)
int main() {
  motorsSetup();
  drive(200, 0);                       // LEFT side alone, forward
  bool chA = pwm_duty[ENA] > 0, chB = pwm_duty[ENB] > 0, aFwd = pin_state[IN1] && !pin_state[IN2], bFwd = pin_state[IN3] && !pin_state[IN4];
  if (MOTOR_SWAP_SIDES) CHECK("swap: left wheels are on channel B", chB && !chA);
  else                  CHECK("normal: left wheels are on channel A", chA && !chB);
  if (MOTOR_SWAP_SIDES) CHECK("polarity of left wheels follows MOTOR_INVERT_LEFT", MOTOR_INVERT_LEFT ? !bFwd : bFwd);
  else                  CHECK("polarity of left wheels follows MOTOR_INVERT_LEFT", MOTOR_INVERT_LEFT ? !aFwd : aFwd);
  drive(0, 200);                       // RIGHT side alone, forward
  chA = pwm_duty[ENA] > 0; chB = pwm_duty[ENB] > 0; aFwd = pin_state[IN1] && !pin_state[IN2]; bFwd = pin_state[IN3] && !pin_state[IN4];
  if (MOTOR_SWAP_SIDES) CHECK("swap: right wheels are on channel A", chA && !chB);
  else                  CHECK("normal: right wheels are on channel B", chB && !chA);
  if (MOTOR_SWAP_SIDES) CHECK("polarity of right wheels follows MOTOR_INVERT_RIGHT", MOTOR_INVERT_RIGHT ? !aFwd : aFwd);
  else                  CHECK("polarity of right wheels follows MOTOR_INVERT_RIGHT", MOTOR_INVERT_RIGHT ? !bFwd : bFwd);
  printf("%s\n", fails ? "WIRING TEST FAILED" : "WIRING TEST PASSED");
  return fails;
}
