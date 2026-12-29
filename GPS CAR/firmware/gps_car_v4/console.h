// console.h - Serial Monitor (115200) tools for the bench calibrations. Type 'h' for the list.
#pragma once
void consoleHelp();
void consoleUpdate();      // call every loop
void consoleHeartbeat();   // one status line per second
