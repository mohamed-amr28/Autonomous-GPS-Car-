#include <Arduino.h>
#include "config.h"
#include "motors.h"
#include "encoders.h"
#include "mock_world.h"
extern void (*g_isr[64])();
extern uint32_t pwm_duty[64];

static double accL = 0, accR = 0;
static double speed(double gain, uint32_t duty) { return duty == 0 ? 0 : gain * (duty - 110.0) / 145.0 * 400.0; }   // ticks/s
static void physics(double gainL, double gainR, int ms) {          // fire encoder interrupts like real wheels would
  accL += speed(gainL, pwm_duty[ENA]) * ms / 1000.0;
  accR += speed(gainR, pwm_duty[ENB]) * ms / 1000.0;
  int nl = (int)accL, nr = (int)accR; accL -= nl; accR -= nr;
  int n = std::max(nl, nr), slot = n ? (ms * 1000) / (n + 1) : ms * 1000;
  int used = 0;
  for (int i = 0; i < n; i++) { delayMicroseconds(slot); used += slot; if (i < nl) g_isr[ENC_L_PIN](); delayMicroseconds(400); used += 400; if (i < nr) g_isr[ENC_R_PIN](); }
  if (used < ms * 1000) delayMicroseconds(ms * 1000 - used);
}
static void trial(const char* name, bool sync, double gl, double gr, int l, int r, double seconds) {
  motorsSync(sync);
  long l0 = encTicksL(), r0 = encTicksR();
  drive(l, r);
  for (int t = 0; t < seconds * 200; t++) { encodersUpdate(); motorsUpdate(); physics(gl, gr, 5); }
  stopCar(); encodersUpdate();
  long dl = encTicksL() - l0, dr = encTicksR() - r0;
  printf("%-34s L=%5ld R=%5ld  diff=%4ld ticks (%.1f %%)\n", name, dl, dr, dl - dr, 100.0 * (dl - dr) / (double)std::max(dl, 1L));
}
int main() {
  motorsSetup(); encodersSetup(); advanceMs(100);
  trial("matched motors, sync OFF", false, 1.00, 1.00, 200, 200, 5);
  trial("right motor 15% weak, sync OFF", false, 1.00, 0.85, 200, 200, 5);
  trial("right motor 15% weak, sync ON", true, 1.00, 0.85, 200, 200, 5);
  trial("LEFT motor 15% weak, sync ON", true, 0.85, 1.00, 200, 200, 5);
  trial("steering 70/100 ratio, sync ON", true, 1.00, 0.85, 200, 140, 5);
  return 0;
}
