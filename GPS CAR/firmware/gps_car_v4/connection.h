// connection.h - Wi-Fi link to the laptop server. All networking runs in its own FreeRTOS task on core 0,
// so a slow or dead network can never block the sensor / motor loop (which runs on core 1).
#pragma once
#include <Arduino.h>

struct Telemetry {                  // filled by the main loop, sent by the network task
  int  front, left, right, rear;    // cm (FAR_CM = nothing heard)
  bool hasScan;                     // scan values below are valid
  int  scanL, scanC, scanR;         // cm: 45 deg left, centre, 45 deg right
  char phase[8];                    // DRIVE SCAN WAIT TURN BACK BYPASS BLOCKED IDLE
  int  batPct;
  bool batLow;                      // battery below LOW_V: the car refuses to drive
  float batV;
  long encL, encR;                  // encoder ticks (0 if no encoders)
  float tpsL, tpsR;
  bool localStop;                   // the car stopped itself because of an obstacle
};

struct Command {                    // the server's newest reply
  bool     valid;
  uint32_t seq;                     // equals the seq of the telemetry packet it answers
  char     cmd[8];                  // STOP FORWARD REVERSE LEFT RIGHT
  char     state[16];               // MANUAL AUTO RETURN_TO_HOME EMERGENCY_STOP FAIL_SAFE
  int      speed;                   // 0..100 %
  int      steer;                   // -100 (left) .. +100 (right), FORWARD only
  int      turnDeg;                 // LEFT/RIGHT: rotate exactly this many degrees, then stop (0 = keep spinning)
  int      ttlMs;                   // the command is only valid this long
  bool     estop;
  unsigned long rxAt;               // millis() when it arrived
};

void     netSetup();
void     netPublish(const Telemetry& t);     // newest sensor snapshot (cheap, call every loop)
void     netKick();                          // send a packet right now instead of waiting for the timer
bool     netGetCommand(Command& c);          // copy of the newest reply, false if none yet
uint32_t netNextSeq();                       // seq the NEXT packet will carry (to ignore older replies)
unsigned long netLinkAgeMs();                // ms since the last good reply (huge if never)
bool     netWifiUp();
