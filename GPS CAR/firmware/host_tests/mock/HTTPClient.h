#pragma once
#include "WiFi.h"
struct HTTPClient { bool begin(WiFiClient&,const char*){return true;} void setReuse(bool){} void setConnectTimeout(int){} void setTimeout(int){}
  void addHeader(const char*,const char*){} int POST(uint8_t*,size_t){return 200;} String getString(){String s; s.s[0]=0; return s;} void end(){} };
