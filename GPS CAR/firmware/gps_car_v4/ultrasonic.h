// ultrasonic.h - 4 sensors. The front one looks straight ahead; it only turns for a scan (see avoid.cpp).
#pragma once

enum { US_FRONT, US_REAR, US_LEFT, US_RIGHT };

void ultrasonicSetup();
void ultrasonicUpdate();          // call every loop: front every time, one of the other three in turn
int  ultrasonicRead(int i);       // ping ONE sensor now (blocks up to ECHO_TIMEOUT_US), cm, FAR_CM if no echo
int  ultrasonicMedian(int i, int n);   // n pings (max 7), the median - used for the scan
int  frontCm();                   // straight ahead (median of the last 3 pings; very close echoes are trusted at once)
int  rearCm();
int  leftCm();
int  rightCm();
void ultrasonicFrontHold(bool hold);   // true while the servo looks sideways: the front history is not updated
void ultrasonicSeedFront(int cmv);     // after the scan: restart the front history from one centred reading
