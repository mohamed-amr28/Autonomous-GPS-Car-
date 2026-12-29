// battery.h - read the battery voltage
#pragma once

float batteryVolts();   // battery voltage in volts
int   batteryPercent(); // rough 0..100 from the cell voltage (linear 3.3 V..4.2 V per cell)
bool  batteryLow();     // true when below LOW_V for LOW_BATT_SECONDS (with hysteresis); false if nothing is wired to the pin
