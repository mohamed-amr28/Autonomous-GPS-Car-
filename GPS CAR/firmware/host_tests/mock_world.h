#pragma once
#include <functional>
#include "connection.h"
struct WorldT {
  double rear = 300, left = 300, right = 300;
  std::function<double(double)> front = [](double) { return 300.0; };   // distance seen by the front sensor at a servo angle
};
extern WorldT world;
void advanceMs(unsigned long ms);
int motorL(); int motorR();
extern Telemetry lastPublished; extern bool kicked;
void fakeSetLinkAge(unsigned long a);
void fakeReply(const char *state, const char *cmd, int speed, int steer, int turnDeg, bool estop);
void fakeRefresh();
double servoDeg();
