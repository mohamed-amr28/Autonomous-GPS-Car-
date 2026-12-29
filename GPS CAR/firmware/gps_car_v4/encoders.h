// encoders.h - wheel tick counters (one channel per wheel; direction comes from the motor command)
#pragma once

void  encodersSetup();
void  encodersUpdate();            // call every loop: refreshes the speed numbers
void  encodersSetDir(int l, int r);// +1 forward, -1 backward, 0 stopped (called by motors.cpp)
bool  encodersEnabled();
long  encTicksL();                 // signed position since power-up
long  encTicksR();
float encTpsL();                   // ticks per second (smoothed, always >= 0)
float encTpsR();
