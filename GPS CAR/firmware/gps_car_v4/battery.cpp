// battery.cpp - only file that reads the battery pin
// The voltage is measured once per second and the result is reused, so asking for it
// many times (every status message) costs nothing and never blocks the loop.
#include <Arduino.h>
#include "config.h"
#include "battery.h"

float batteryVolts() {
  static unsigned long last = 0;
  static float v = 0;
  if (last == 0 || millis() - last > 1000) {
    last = millis();
    long mv = 0;
    for (int i = 0; i < 10; i++) mv += analogReadMilliVolts(BATTERY);  // average 10 reads
    v = mv / 10000.0 * DIV_RATIO;                                      // mV to V, then undo the divider
  }
  return v;
}

int batteryPercent() {
  float perCell = batteryVolts() / BATT_CELLS;
  int p = (int)lroundf((perCell - 3.3f) / (4.2f - 3.3f) * 100.0f);
  return constrain(p, 0, 100);
}

bool batteryLow() {
  static bool low = false;
  static unsigned long since = 0;       // when the voltage first fell below LOW_V (0 = it is not below)
  float v = batteryVolts();
  if (v < 1.0f) return false;           // nothing on the pin (USB-only bench): not a low battery
  if (low) {
    if (v > LOW_V + LOW_BATT_RESUME_V) { low = false; since = 0; }
  } else if (v < LOW_V) {
    if (since == 0) since = millis();
    else if (millis() - since > LOW_BATT_SECONDS * 1000UL) low = true;
  } else {
    since = 0;
  }
  return low;
}
