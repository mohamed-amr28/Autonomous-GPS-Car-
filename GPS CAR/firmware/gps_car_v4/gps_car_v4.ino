// gps_car_v4.ino - ESP32 car firmware.
// The car senses (4 ultrasonics, encoders, battery), obeys the laptop AI, and protects itself.
// GPS and compass now come from a phone on the car -> laptop (see laptop_server/static/phone.html).
// Arduino IDE: ESP32 board package 3.x (uses ledcAttach). Edit config.h first: Wi-Fi name/password and SERVER_IP.
#include <esp_system.h>
#include "config.h"
#include "motors.h"
#include "servo.h"
#include "ultrasonic.h"
#include "encoders.h"
#include "battery.h"
#include "connection.h"
#include "avoid.h"
#include "console.h"

void setup() {
  Serial.begin(115200);
  Serial.printf("\n[BOOT] gps_car_v4, encoders %s\n", USE_ENCODERS ? "ON" : "OFF");
  Serial.printf("[BOOT] reset reason %d (1 = power on, 9 = BROWNOUT -> weak 3.3 V / servo or Wi-Fi spike, 4 = crash, 5-7 = watchdog)\n",
                (int)esp_reset_reason());
  if (!strcmp(WIFI_SSID, "CHANGE_ME"))
    Serial.println(F("[BOOT] !!! Edit WIFI_SSID, WIFI_PASS and SERVER_IP in config.h first, then upload again !!!"));
  motorsSetup();
  ultrasonicSetup();
  encodersSetup();
  brainSetup();            // servo straight ahead
  netSetup();              // Wi-Fi task on core 0
  consoleHelp();
}

void loop() {
  ultrasonicUpdate();      // front every loop, rear/left/right in turn
  encodersUpdate();
  brainUpdate();           // safety + obstacle sequence + obeys the server command
  motorsUpdate();          // encoder straight-line sync

  Telemetry t;
  brainFill(t);
  netPublish(t);
  if (brainTakeKick()) netKick();

  consoleUpdate();
  consoleHeartbeat();
}
