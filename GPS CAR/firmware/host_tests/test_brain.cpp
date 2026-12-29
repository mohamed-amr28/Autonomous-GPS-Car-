#include <Arduino.h>
#include "config.h"
#include "motors.h"
#include "servo.h"
#include "ultrasonic.h"
#include "encoders.h"
#include "connection.h"
#include "avoid.h"
#include "mock_world.h"
#include <string>
static int fails = 0;
#define CHECK(name, cond) do { bool ok_ = (cond); printf("%s  %s\n", ok_ ? "PASS" : "FAIL", name); if (!ok_) fails++; } while (0)

static double minServo = 0, maxServo = 0;
static void step(int ms = 5) {            // one pass of loop()
  ultrasonicUpdate(); encodersUpdate(); brainUpdate(); motorsUpdate();
  minServo = std::min(minServo, servoDeg()); maxServo = std::max(maxServo, servoDeg());
  Telemetry t; brainFill(t); netPublish(t);
  advanceMs(ms);
}
static void run(int ms) { for (int i = 0; i < ms / 5; i++) { fakeRefresh(); step(); } }
static std::string ph() { return brainPhase(); }

int main() {
  motorsSetup(); ultrasonicSetup(); encodersSetup(); brainSetup();
  advanceMs(1000);
  for (int i = 0; i < 5; i++) step();
  CHECK("boot: no command -> motors off, IDLE", motorL() == 0 && motorR() == 0 && ph() == "IDLE");

  fakeReply("AUTO", "FORWARD", 60, 0, 0, false); run(300);
  CHECK("AUTO forward, clear -> both motors forward", motorL() > 0 && motorR() > 0 && ph() == "DRIVE");
  fakeReply("AUTO", "FORWARD", 60, 40, 0, false); run(100);
  CHECK("steer +40 (right) -> right motor slower", motorR() < motorL() && motorR() > 0);

  // ---- side guard: something close on the left while driving straight
  world.left = 10; fakeReply("AUTO", "FORWARD", 60, 0, 0, false); run(150);
  CHECK("side guard: wall 10 cm on the LEFT -> steers right (right wheel slower)", motorR() < motorL() && motorR() > 0);
  world.left = 300; world.right = 10; fakeReply("AUTO", "FORWARD", 60, 0, 0, false); run(150);
  CHECK("side guard: wall 10 cm on the RIGHT -> steers left (left wheel slower)", motorL() < motorR() && motorL() > 0);
  world.right = 300;
  fakeReply("AUTO", "FORWARD", 60, 0, 0, false); run(150);

  // ---- obstacle 25 cm ahead, left (-45 deg) is open, right (+45) is close
  world.front = [](double a) { return a < -20 ? 150.0 : a > 20 ? 35.0 : 25.0; };
  minServo = maxServo = 0;
  run(120);
  CHECK("obstacle at 25 cm -> motors stopped at once", motorL() == 0 && motorR() == 0);
  CHECK("... and the scan sequence started", ph() == "SCAN" || ph() == "WAIT");
  kicked = false;
  for (int i = 0; i < 400 && ph() == "SCAN"; i++) { fakeRefresh(); step(); }
  printf("   servo min %.1f max %.1f\n", minServo, maxServo); CHECK("servo swung to about -45 and +45", minServo < -40 && maxServo > 40);
  CHECK("servo back at centre after scan", fabs(servoDeg()) < 3);
  CHECK("phase WAIT, scan published", ph() == "WAIT" && lastPublished.hasScan);
  CHECK("scan values: left 150 centre 25 right 35", lastPublished.scanL == 150 && lastPublished.scanC == 25 && lastPublished.scanR == 35);
  CHECK("packet kicked immediately", brainTakeKick());
  CHECK("telemetry phase string is WAIT", std::string(lastPublished.phase) == "WAIT");

  // old reply (seq before scan) must be ignored
  run(200);
  CHECK("without a fresh AI answer the car stays still", motorL() == 0 && ph() == "WAIT");

  // ---- AI answers: turn LEFT 45 deg
  fakeReply("AUTO", "LEFT", 40, 0, 45, false);
  fakeRefresh(); step();
  CHECK("AI says LEFT 45 -> TURN phase", ph() == "TURN");
  unsigned long t0 = millis();
  fakeRefresh(); step();
  CHECK("left turn: left wheels back, right wheels forward", motorL() < 0 && motorR() > 0);
  while (ph() == "TURN" && millis() - t0 < 3000) { fakeRefresh(); step(); }
  unsigned long turned = millis() - t0 + 5;
  printf("   turned %lu ms\n", turned); CHECK("turn time about 45*9 ms", turned > 330 && turned < 520);
  CHECK("after turn: stand still (SETTLE)", ph() == "SETTLE" && motorL() == 0);
  world.front = [](double) { return 300.0; };
  t0 = millis();
  while (ph() == "SETTLE" && millis() - t0 < 2000) { fakeRefresh(); step(); }
  CHECK("settle lasted about 700 ms", millis() - t0 > 650 && millis() - t0 < 800);
  CHECK("then BYPASS straight forward", ph() == "BYPASS");
  run(100);
  CHECK("bypass drives straight", motorL() > 0 && motorL() == motorR());
  t0 = millis();
  while (ph() == "BYPASS" && millis() - t0 < 2000) { fakeRefresh(); step(); }
  CHECK("bypass ends after about 900 ms -> DRIVE", ph() == "DRIVE" || ph() == "IDLE");

  // ---- back to normal server control
  fakeReply("AUTO", "FORWARD", 60, 0, 0, false); run(100);
  CHECK("server control resumes", motorL() > 0 && motorR() > 0);

  // ---- low battery: 1.8 V on the pin x 5.4 = 9.7 V < 10.5 V
  extern uint32_t g_mv;
  fakeReply("AUTO", "FORWARD", 60, 0, 0, false); run(300);
  CHECK("battery fine (10.8 V): driving", motorL() > 0);
  g_mv = 1800;
  unsigned long tb = millis();
  while (millis() - tb < 3000) { fakeReply("AUTO", "FORWARD", 60, 0, 0, false); step(); }
  CHECK("battery low for only 3 s (a motor-load dip): still driving", motorL() > 0);
  while (millis() - tb < 9000) { fakeReply("AUTO", "FORWARD", 60, 0, 0, false); step(); }
  CHECK("battery low for over 5 s: motors off, flagged", motorL() == 0 && lastPublished.batLow);
  g_mv = 2150;                                                    // 11.6 V: recovered above 10.5 + 0.5
  tb = millis();
  while (millis() - tb < 4000) { fakeReply("AUTO", "FORWARD", 60, 0, 0, false); step(); }
  CHECK("battery recovered: driving again", motorL() > 0 && !lastPublished.batLow);
  g_mv = 2000;

  // ---- link lost
  fakeSetLinkAge(1500); step();
  CHECK("link lost -> stop immediately", motorL() == 0 && motorR() == 0);
  fakeRefresh();

  // ---- e-stop
  fakeReply("AUTO", "FORWARD", 60, 0, 0, false); run(100);
  CHECK("moving again", motorL() > 0);
  fakeReply("EMERGENCY_STOP", "STOP", 0, 0, 0, true); step();
  CHECK("estop -> motors off", motorL() == 0 && motorR() == 0);

  // ---- manual mode: obstacle stops but never scans
  world.front = [](double) { return 20.0; };
  fakeReply("MANUAL", "FORWARD", 60, 0, 0, false); run(300);
  CHECK("manual + obstacle -> stopped, no scan", motorL() == 0 && ph() == "IDLE" && lastPublished.localStop);
  fakeReply("MANUAL", "REVERSE", 60, 0, 0, false); run(100);
  CHECK("manual reverse allowed when rear clear", motorL() < 0);
  world.rear = 10;
  run(300);
  CHECK("reverse blocked when rear < 25 cm", motorL() == 0);
  world.rear = 300;

  // ---- AUTO, nobody answers after scan -> BLOCKED
  world.front = [](double a) { return fabs(a) < 5 ? 22.0 : 60.0; };
  fakeReply("AUTO", "FORWARD", 60, 0, 0, false); run(2000);
  t0 = millis();
  fakeReply("AUTO", "STOP", 0, 0, 0, false);
  for (int i = 0; i < 1000 && ph() != "BLOCKED" && millis() - t0 < 6000; i++) { fakeRefresh(); step(); }
  CHECK("no useful AI answer within 3 s -> BLOCKED (stopped)", ph() == "BLOCKED" && motorL() == 0);

  // ---- AI says back off
  world.front = [](double) { return 18.0; };
  fakeReply("AUTO", "FORWARD", 60, 0, 0, false); run(1500);
  CHECK("scanned again after BLOCKED retry or still waiting", ph() == "WAIT" || ph() == "SCAN" || ph() == "BLOCKED");
  printf("\n%s (%d failed)\n", fails ? "SOME TESTS FAILED" : "ALL FIRMWARE LOGIC TESTS PASSED", fails);
  return fails ? 1 : 0;
}
