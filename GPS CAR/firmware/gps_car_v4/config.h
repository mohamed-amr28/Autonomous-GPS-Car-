// config.h - ALL pins and tunable numbers live here (nothing else defines a pin or a threshold).
// Sections marked [CALIBRATE] must be measured on your car - see CALIBRATION.md.
#pragma once

// ================= 1. PINS =================
// Motors (L298N): left = A, right = B
#define ENA 25
#define IN1 26
#define IN2 27
#define ENB 17
#define IN3 16
#define IN4 4

// Ultrasonic (own Trig and Echo for each)
#define TRIG_FRONT 32
#define TRIG_REAR  14
#define TRIG_LEFT  12
#define TRIG_RIGHT 23
#define ECHO_FRONT 36   // VP   (ECHO is 5 V! use a 1k/2k divider to get 3.3 V into the ESP32)
#define ECHO_REAR  39   // VN
#define ECHO_LEFT  34
#define ECHO_RIGHT 35

// Servo that carries the FRONT ultrasonic, battery divider
#define SERVO   13
#define BATTERY 33      // ADC1 pin

// Wheel encoders. These two pins were the dead GPS (18) and the on-car compass SDA (19).
#define ENC_L_PIN 18
#define ENC_R_PIN 19

// ================= 2. WI-FI LINK TO THE LAPTOP =================
#define WIFI_SSID  "CHANGE_ME"          // the hotspot phone
#define WIFI_PASS  "CHANGE_ME"
#define SERVER_IP  "192.168.43.100"     // laptop IP on the hotspot (run ipconfig / ip a on the laptop)
#define SERVER_PORT 5000                // plain HTTP port of server.py (phones use the HTTPS port 5443)
#define SEND_PERIOD_MS 150              // telemetry period (about 6-7 packets per second)
#define HTTP_TIMEOUT_MS 700             // give up on one request after this long
#define LINK_LOST_MS 1000               // no good reply for this long -> the car stops by itself

// ================= 3. MOTORS =================
#define PWM_HZ 1000
#define PWM_BITS 8
#define MOTOR_MIN 150          // [CALIBRATE] lowest PWM that really moves the car (raise it if motors only hum)
// Wiring fixes in software (instead of re-soldering). Find out which you need with console 'w' (see CALIBRATION.md).
// "left" = the wheels on the car's LEFT side, looking from behind the car.
#define MOTOR_SWAP_SIDES 0     // 1 = the left wheels are wired to channel B (OUT3/OUT4) and the right wheels to channel A (OUT1/OUT2)
#define MOTOR_INVERT_LEFT 0    // 1 = the left wheels turn backward when told "forward" (swap that side's two motor wires, or set 1)
#define MOTOR_INVERT_RIGHT 0   // 1 = the same for the right side
#define MOTOR_TRIM_L 1.00f     // [CALIBRATE] open-loop drift fix: if the car pulls RIGHT, raise TRIM_L (or lower TRIM_R)
#define MOTOR_TRIM_R 1.00f

// ================= 4. ENCODERS (optional until installed) =================
#define USE_ENCODERS 0         // set to 1 after the encoders are mounted and wired
#define ENC_BOTH_EDGES 1       // 1 = count rising+falling edges (2x resolution), 0 = rising only
#define ENC_PPR 40             // [CALIBRATE] counted ticks per WHEEL revolution (turn the wheel by hand, use console 'e')
#define ENC_DEBOUNCE_US 300    // ignore edges closer than this (noise)
#define SYNC_KP 0.03f          // straight-line sync: speed change per tick of difference (0.03 = 3 %)
#define SYNC_MAX 0.35f         // sync may change the slower/faster wheel by at most +-35 %
#define SYNC_MS 50             // sync update period
#define WHEEL_DIAM_MM 65       // [CALIBRATE] measure the wheel
#define TRACK_MM 150           // [CALIBRATE] distance between left and right wheel contact patches
#define TURN_FUDGE 1.5f        // [CALIBRATE] skid-steer slip factor, tune with console 't' (2WD caster ~1.0, 4WD 1.4-1.8)

// ================= 5. TURNS (executed by the car, ordered by the AI) =================
#define TURN_PWM 190           // [CALIBRATE] spin power used for measured turns (0..255)
#define TURN_MS_PER_DEG 9.0f   // [CALIBRATE] used when encoders are OFF: milliseconds of spin per degree
#define TURN_TIMEOUT_EXTRA_MS 700
#define SETTLE_MS 700          // stand still after a turn so the phone compass can catch up

// ================= 6. SERVO + OBSTACLE SCAN =================
#define SERVO_HZ 50
#define SERVO_BITS 16
#define SERVO_MIN_US 500       // pulse at 0 degrees
#define SERVO_MAX_US 2400      // pulse at 180 degrees
#define SERVO_TRIM_DEG 0       // [CALIBRATE] add/subtract degrees until "0" looks exactly straight ahead
#define SERVO_INVERT 0         // [CALIBRATE] 1 if "left" scan actually looks right
#define SERVO_LIMIT 80         // never command more than this many degrees from centre
#define SCAN_ANGLE 45          // look this many degrees left and right when blocked
#define SERVO_SETTLE_MS 350    // wait for the servo to arrive (and the sensor to stop wobbling)
#define SCAN_SAMPLES 5         // readings per scan direction (median is used)

// ================= 7. ULTRASONIC =================
#define ECHO_TIMEOUT_US 12000  // stop waiting for an echo (about 2 m)
#define FAR_CM 200             // reported when nothing is heard
#define US_US_PER_CM 58.3f     // [CALIBRATE] microseconds of echo per cm (58.3 at 20 C, about 57.3 at 35 C)
#define US_OFFSET_FRONT 0      // [CALIBRATE] per-sensor offset in cm (tape measure at 30 cm)
#define US_OFFSET_REAR  0
#define US_OFFSET_LEFT  0
#define US_OFFSET_RIGHT 0
#define US_CRITICAL_CM 15      // a single reading below this is trusted immediately (no median wait)

// ================= 8. SAFETY (local, never waits for the laptop) =================
#define STOP_FB 30             // front obstacle: stop and scan (cm)
#define STOP_REAR 25           // rear obstacle: do not reverse (cm)
#define SIDE_MIN 12            // do not pivot toward a side closer than this (cm)
#define SIDE_GUARD_CM 20       // driving forward: a side sensor closer than this steers the car away from that side
#define SIDE_GUARD_STEER 45    // how hard (steer percent, same scale as the server's steer)

// ================= 9. AVOIDANCE SEQUENCE =================
#define DECISION_TIMEOUT_MS 3000   // waited this long for the AI's answer after a scan -> BLOCKED
#define BLOCKED_RETRY_MS 2500      // BLOCKED: scan again this often
#define MAX_SCANS 5                // scans in a row without making progress -> BLOCKED
#define BACK_PWM 170               // reverse power when the AI says back off
#define BACK_MS 500
#define BYPASS_PWM 170             // straight push after the avoidance turn, so we clear the corner
#define BYPASS_MS 900

// ================= 10. BATTERY =================
#define DIV_RATIO 5.4          // [CALIBRATE] divider (22k+22k+10k)/10k; compare with a multimeter
#define LOW_V 10.5             // low-battery flag (V)
#define BATT_CELLS 3           // 3S = 11.1 V nominal (your divider/LOW_V imply 3S). Change if the pack differs.
#define LOW_BATT_STOP 1        // 1 = the car refuses to drive while the battery is low (protects the cells). Set 0 until the divider is built.
#define LOW_BATT_SECONDS 5     // below LOW_V for this long (motor load makes the voltage dip for a moment) -> low
#define LOW_BATT_RESUME_V 0.5  // and it is released only after recovering above LOW_V + this
