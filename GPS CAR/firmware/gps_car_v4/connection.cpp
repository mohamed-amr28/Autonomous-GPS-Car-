// connection.cpp - Wi-Fi + HTTP client in a background task.
// Protocol (all JSON, see API.md):
//   car -> server   POST /car/telemetry   sensors + phase (+ scan after an obstacle stop)
//   server -> car   reply                 {"seq":..,"state":"AUTO","cmd":"FORWARD","speed":65,"steer":-12,"turn_deg":0,"ttl_ms":600,"estop":false}
#include <Arduino.h>
#include <WiFi.h>
#include <HTTPClient.h>
#include "config.h"
#include "connection.h"

static portMUX_TYPE mux = portMUX_INITIALIZER_UNLOCKED;
static Telemetry tel;                         // newest snapshot from the main loop
static bool haveTel = false;
static Command cmdNow;                        // newest reply
static volatile bool kick = false;
static volatile uint32_t nextSeq = 1;
static volatile unsigned long lastOk = 0;     // 0 = never

// ---- tiny JSON reader for the flat reply (the server writes it, so the format is known) ----
static const char* jFind(const char* js, const char* key) {
  char pat[24];
  snprintf(pat, sizeof pat, "\"%s\"", key);
  const char* p = strstr(js, pat);
  if (!p) return nullptr;
  p += strlen(pat);
  while (*p == ' ' || *p == ':' || *p == '\t') p++;
  return p;
}
static long jInt(const char* js, const char* key, long def) {
  const char* p = jFind(js, key);
  return p ? strtol(p, nullptr, 10) : def;
}
static bool jBool(const char* js, const char* key, bool def) {
  const char* p = jFind(js, key);
  return p ? strncmp(p, "true", 4) == 0 : def;
}
static void jStr(const char* js, const char* key, char* out, size_t n) {
  const char* p = jFind(js, key);
  out[0] = 0;
  if (!p || *p != '"') return;
  p++;
  size_t i = 0;
  while (*p && *p != '"' && i < n - 1) out[i++] = *p++;
  out[i] = 0;
}

static bool parseReply(const char* js, Command& c) {
  if (!jFind(js, "cmd") || !jFind(js, "seq")) return false;
  c.seq = (uint32_t)jInt(js, "seq", 0);
  jStr(js, "cmd", c.cmd, sizeof c.cmd);
  jStr(js, "state", c.state, sizeof c.state);
  c.speed = constrain((int)jInt(js, "speed", 0), 0, 100);
  c.steer = constrain((int)jInt(js, "steer", 0), -100, 100);
  c.turnDeg = constrain((int)jInt(js, "turn_deg", 0), 0, 180);
  c.ttlMs = constrain((int)jInt(js, "ttl_ms", 600), 100, 3000);
  c.estop = jBool(js, "estop", false);
  c.rxAt = millis();
  c.valid = true;
  return true;
}

static int buildJson(char* b, size_t n, const Telemetry& t, uint32_t seq) {
  int k = snprintf(b, n,
    "{\"seq\":%lu,\"front_cm\":%d,\"left_cm\":%d,\"right_cm\":%d,\"rear_cm\":%d,"
    "\"phase\":\"%s\",\"battery_pct\":%d,\"battery_v\":%.1f,\"battery_low\":%s,\"local_stop\":%s",
    (unsigned long)seq, t.front, t.left, t.right, t.rear,
    t.phase, t.batPct, t.batV, t.batLow ? "true" : "false", t.localStop ? "true" : "false");
  if (t.hasScan)
    k += snprintf(b + k, n - k, ",\"scan\":{\"left_cm\":%d,\"center_cm\":%d,\"right_cm\":%d}", t.scanL, t.scanC, t.scanR);
  if (USE_ENCODERS)
    k += snprintf(b + k, n - k, ",\"enc\":{\"l\":%ld,\"r\":%ld,\"l_tps\":%.0f,\"r_tps\":%.0f}", t.encL, t.encR, t.tpsL, t.tpsR);
  k += snprintf(b + k, n - k, "}");
  return k;
}

static void netTask(void*) {
  WiFiClient client;
  HTTPClient http;
  char url[64];
  snprintf(url, sizeof url, "http://%s:%d/car/telemetry", SERVER_IP, SERVER_PORT);
  unsigned long lastSend = 0, lastTry = 0;
  for (;;) {
    if (WiFi.status() != WL_CONNECTED) {
      if (millis() - lastTry > 3000) {            // reconnect every 3 s, forever
        lastTry = millis();
        Serial.println("[NET] Wi-Fi down, reconnecting");
        WiFi.disconnect();
        WiFi.begin(WIFI_SSID, WIFI_PASS);
      }
      vTaskDelay(50 / portTICK_PERIOD_MS);
      continue;
    }
    bool due = millis() - lastSend >= SEND_PERIOD_MS;
    if ((due || kick) && haveTel) {
      kick = false;
      lastSend = millis();
      Telemetry t;
      portENTER_CRITICAL(&mux);
      t = tel;
      portEXIT_CRITICAL(&mux);
      uint32_t seq = nextSeq++;
      char body[420];
      int n = buildJson(body, sizeof body, t, seq);
      http.begin(client, url);
      http.setReuse(true);
      http.setConnectTimeout(HTTP_TIMEOUT_MS);
      http.setTimeout(HTTP_TIMEOUT_MS);
      http.addHeader("Content-Type", "application/json");
      int code = http.POST((uint8_t*)body, n);
      if (code == 200) {
        String r = http.getString();
        Command c;
        memset(&c, 0, sizeof c);
        if (parseReply(r.c_str(), c)) {
          portENTER_CRITICAL(&mux);
          cmdNow = c;
          portEXIT_CRITICAL(&mux);
          lastOk = millis();
        }
      } else {
        static unsigned long lp = 0;
        if (millis() - lp > 2000) { lp = millis(); Serial.printf("[NET] POST failed: %d\n", code); }
      }
      http.end();
    }
    vTaskDelay(5 / portTICK_PERIOD_MS);
  }
}

void netSetup() {
  memset(&cmdNow, 0, sizeof cmdNow);
  WiFi.mode(WIFI_STA);
  WiFi.setSleep(false);                           // lower latency, fewer drops
  WiFi.setAutoReconnect(true);
  WiFi.begin(WIFI_SSID, WIFI_PASS);
  Serial.printf("[NET] connecting to %s, server %s:%d\n", WIFI_SSID, SERVER_IP, SERVER_PORT);
  xTaskCreatePinnedToCore(netTask, "net", 8192, nullptr, 1, nullptr, 0);
}

void netPublish(const Telemetry& t) {
  portENTER_CRITICAL(&mux);
  tel = t;
  haveTel = true;
  portEXIT_CRITICAL(&mux);
}

void netKick() { kick = true; }

bool netGetCommand(Command& c) {
  portENTER_CRITICAL(&mux);
  c = cmdNow;
  portEXIT_CRITICAL(&mux);
  return c.valid;
}

uint32_t netNextSeq() { return nextSeq; }

unsigned long netLinkAgeMs() { return lastOk == 0 ? 0xFFFFFFFFUL : millis() - lastOk; }

bool netWifiUp() { return WiFi.status() == WL_CONNECTED; }
