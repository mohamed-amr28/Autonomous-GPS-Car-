#pragma once
#include "Arduino.h"
#define WL_CONNECTED 3
#define WIFI_STA 1
struct WiFiClient {};
struct WiFiT { int status(){return 3;} void mode(int){} void begin(const char*,const char*){} void setSleep(bool){} void setAutoReconnect(bool){} void disconnect(){} };
extern WiFiT WiFi;
