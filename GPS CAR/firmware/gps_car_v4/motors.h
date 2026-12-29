// motors.h - move the wheels (the only file pair that touches the motor pins)
#pragma once

void motorsSetup();
void drive(int left, int right);   // -255..255 each side: sets the TARGET (sync keeps the two sides matched)
void motorsUpdate();               // call every loop: straight-line sync from the encoders (does nothing without them)
void stopCar();
void motorsSync(bool on);         // false = raw open-loop drive (only for the trim calibration test)
