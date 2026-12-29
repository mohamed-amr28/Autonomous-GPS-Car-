// Minimal host stub of the Arduino-ESP32 API, ONLY for compile/logic checks on a PC.
#pragma once
#include <cstdint>
#include <cstring>
#include <cstdio>
#include <cstdlib>
#include <cmath>
#include <cstdarg>
#include <algorithm>
using std::min; using std::max;
#define IRAM_ATTR
#define PI 3.14159265358979f
#define HIGH 1
#define LOW 0
#define INPUT 0
#define OUTPUT 1
#define INPUT_PULLUP 2
#define RISING 1
#define CHANGE 3
#define F(x) x
#define constrain(a,lo,hi) ((a)<(lo)?(lo):((a)>(hi)?(hi):(a)))
inline long map(long x,long a,long b,long c,long d){return (x-a)*(d-c)/(b-a)+c;}
unsigned long millis(); unsigned long micros(); void delay(unsigned long ms); void delayMicroseconds(unsigned int us);
void pinMode(int,int); void digitalWrite(int,int); int digitalRead(int);
unsigned long pulseIn(int pin,int state,unsigned long timeout);
int digitalPinToInterrupt(int p); void attachInterrupt(int,void(*)(),int);
void noInterrupts(); void interrupts();
bool ledcAttach(int pin,int freq,int bits); void ledcWrite(int pin,uint32_t duty);
uint32_t analogReadMilliVolts(int pin);
struct String { const char* c_str() const {return s;} char s[400]; };
struct SerialT { void begin(int){} void println(const char*s){puts(s);} void print(const char*s){fputs(s,stdout);} int available(){return 0;} int read(){return -1;}
  void printf(const char*f,...)__attribute__((format(printf,2,3))){va_list a;va_start(a,f);vprintf(f,a);va_end(a);} };
extern SerialT Serial;
typedef int portMUX_TYPE; typedef void* TaskHandle_t;
#define portMUX_INITIALIZER_UNLOCKED 0
#define portENTER_CRITICAL(x) (void)(x)
#define portEXIT_CRITICAL(x) (void)(x)
#define portTICK_PERIOD_MS 1
void vTaskDelay(int);
int xTaskCreatePinnedToCore(void(*)(void*),const char*,int,void*,int,TaskHandle_t*,int);
