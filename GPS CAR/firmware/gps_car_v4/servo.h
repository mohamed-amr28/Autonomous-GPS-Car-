// servo.h - the servo that carries the front ultrasonic. It rests straight ahead and only moves for a scan.
#pragma once

void servoSetup();
void servoTo(int deg);   // negative = left, positive = right, 0 = straight ahead (after SERVO_TRIM_DEG)
