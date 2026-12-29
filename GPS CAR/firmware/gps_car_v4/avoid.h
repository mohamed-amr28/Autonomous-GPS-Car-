// avoid.h - the car's local "brain": safety rules + the obstacle sequence
//   obstacle in front -> STOP -> look left -> look right -> look centre -> send scan to the AI
//   -> AI answers (turn left/right N degrees, or back off) -> turn -> push straight a little -> hand control back.
// Nothing here waits for the network: a stop never depends on the laptop.
#pragma once
#include "connection.h"

void        brainSetup();
void        brainUpdate();                  // call every loop
void        brainFill(Telemetry& t);        // snapshot of sensors + phase for the server
const char* brainPhase();
bool        brainTakeKick();                // true once after a scan finished: send the packet now
void        brainStartTurn(int dir, int deg); // used by the serial console for the turn calibration (dir -1 left, +1 right)
