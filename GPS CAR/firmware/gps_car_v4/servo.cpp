// servo.cpp - only file that touches the servo pin
#include <Arduino.h>
#include "config.h"
#include "servo.h"

void servoTo(int deg) {
  deg = constrain(deg, -SERVO_LIMIT, SERVO_LIMIT);
  if (SERVO_INVERT) deg = -deg;
  deg += SERVO_TRIM_DEG;
  long us = map(90 + deg, 0, 180, SERVO_MIN_US, SERVO_MAX_US);        // angle to pulse width
  ledcWrite(SERVO, us * (1L << SERVO_BITS) / (1000000L / SERVO_HZ));  // pulse to duty
}

void servoSetup() {
  ledcAttach(SERVO, SERVO_HZ, SERVO_BITS);
  servoTo(0);            // straight ahead and stay there
  delay(400);            // let it arrive
}
