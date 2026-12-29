# Calibration list (do them in this order). Serial Monitor 115200; type `h` for the console. [..] = where the number goes.

## 0. Wiring and power checks (not numbers, but they cause 80 % of "it does not work")
1. One common GND: battery, L298N, buck converters, ESP32, all sensors.
2. **HC-SR04 ECHO outputs 5 V; the ESP32 pin takes 3.3 V.** 1k + 2k divider on every ECHO (or a level shifter).
3. Servo + sensors on a separate 5 V buck (not the ESP32 3.3 V pin) with a 470-1000 uF capacitor. ESP32 resets / "reset reason 9" at boot = brownout.
4. Encoder modules (LM393) powered from 3.3 V so their output is 3.3 V.
5b. **The hotspot must be on 2.4 GHz.** The ESP32 cannot join a 5 GHz network (Android: Hotspot -> AP band 2.4 GHz; iPhone: Maximize Compatibility). If the car never connects, this is the first thing to check.
5. Check pins on your board: GPIO 16/17 are not free on WROVER modules; GPIO 12 must not be pulled HIGH at boot.

## 1. Ultrasonic distance (all 4)  - console `d30`
Put a flat wall exactly 30 cm (tape measure) in front of each sensor in turn (or all four). `d30` prints the offset per sensor.
[US_OFFSET_FRONT/REAR/LEFT/RIGHT]. Then check at 100 cm: if the error grows with distance, change [US_US_PER_CM] (58.3 at 20 C, about 57.3 at 35 C).
Aim: front sensor level, 5-8 cm above the floor, nothing of the chassis in its cone; the side sensors point exactly sideways.

## 2. Servo - console `s`
Centre must look dead ahead [SERVO_TRIM_DEG]; "left" must look left [SERVO_INVERT]. Then run a scan in open space: left/centre/right must all read
200 (nothing). If one reads 20-40 cm the beam sees the chassis/wheel at +-45 deg -> lower [SCAN_ANGLE] or move the sensor forward.

## 2b. Motor directions - console `w` (DO THIS BEFORE ANYTHING THAT DRIVES THE CAR)
Wheels OFF the ground, look from behind the car, type `w`. Three 2-second steps: left side alone, right side alone, then what the app's LEFT button does.
| What you see | Set in config.h |
|---|---|
| Step 1 moves the RIGHT wheels (and step 2 the left) | `MOTOR_SWAP_SIDES 1` (this is the case when "Left goes right" but forward/back are fine) |
| A side turns BACKWARD (top of the wheel moves toward the back) | `MOTOR_INVERT_LEFT 1` and/or `MOTOR_INVERT_RIGHT 1` for that side |
| Everything correct | leave all three at 0 |
Upload and type `w` again until all three steps match. Or swap the wires on the L298N instead; the result is the same. In GPS auto mode a mirrored car steers the wrong way and spins, so never skip this.

## 3. Motors
- [MOTOR_MIN]: lowest value at which the car really starts from standstill on the floor at "Slow".
- Drift without encoders: console `m` (wheels OFF the ground) with encoders, otherwise watch the car on a 3 m straight line [MOTOR_TRIM_L / MOTOR_TRIM_R]. Repeat on a charged battery.

## 4. Encoders (when fitted): set [USE_ENCODERS 1]
- Console `e`: turn a wheel exactly one revolution by hand -> ticks per wheel revolution [ENC_PPR] (if the disc is on the motor shaft before the gearbox, it is slots x edges x gear ratio, often 500-1000).
- Measure [WHEEL_DIAM_MM] and [TRACK_MM]. Console `m`: ticks L vs R should now stay equal (sync). Check straight line over 3 m.
- Mounting ideas: slotted disc on the motor shaft (the free rear end of yellow TT motors) + LM393 fork sensor on an L-bracket screwed/glued to the motor body, 1-2 mm air gap, light-shielded; or magnetic/Hall encoder motors. Keep wires away from the motor leads.

## 5. Turning (the AI orders "turn 45 deg")  - console `t`, then `a<real angle>`
`t` does 180 deg. Measure the real angle on the floor, type `a150` -> it prints the corrected [TURN_MS_PER_DEG] (no encoders) or [TURN_FUDGE] (encoders).
Do it on the surface and battery state you will demo on; check 45 deg and 90 deg too. [TURN_PWM] sets the spin power (higher = less sensitive to friction).

## 6. Battery - see the wiring below, then console `v11.80` (multimeter on the pack, motors off) -> corrected [DIV_RATIO]
Divider: pack (+) -> 22k -> 22k -> node -> 10k -> GND; the node goes to GPIO 33 with a 100 nF capacitor to GND. Ratio (22+22+10)/10 = 5.4.
Check [BATT_CELLS] first: measure a fully charged pack (about 12.6 V = 3S, about 8.4 V = 2S) and set [DIV_RATIO], [LOW_V] to match (2S: 22k + 10k, ratio 3.2, LOW_V 7.0).
The car refuses to drive when the battery stays under [LOW_V] for 5 s. If you have not built the divider yet, set [LOW_BATT_STOP 0].

## 7. Phone compass (the most important one for GPS mode)
1. Android: calibrate with the figure-8 in Google Maps, away from metal. iPhone: same via Maps compass.
2. Mount flat, screen up, on a mast 15-20 cm above the motors/battery, away from speakers and magnets. Tilt shown on the phone page must be under 20 deg.
3. Direction check: turn the car clockwise by hand: heading must INCREASE.
4. Mount offset: line the car up with a known direction (compare with a second phone's compass, or a street/wall whose bearing you know) and set the dashboard value [calib heading_offset] until "heading" matches the true heading. If the phone's top edge is not the car's front, this is 90/180/270.
5. [declination]: magnetic -> true north. Alexandria is about +5 deg east; confirm with the NOAA magnetic-field calculator.
6. Motor interference test: heading with motors off vs on (wheels lifted). More than 10 deg change -> move the phone higher/further.

## 8. Phone GPS (outdoors only, open sky)
Wait until accuracy shows under 5 m. Log a minute standing still: the jitter is what the AI must tolerate. [acc_max] rejects bad fixes; the arrival radius is max(3 m, half the accuracy, up to 6 m). Walk 20 m with a tape: distance on the dashboard should match.

## 9. Speed for the ETA - drive 5 m at each speed level, time it -> [cruise_mps].

## 10. Safety distances (with the real car, real speed)
Drive at "Fast" toward a wall in MANUAL and see how far it rolls after the stop. [STOP_FB] must be that distance plus 10 cm. Then tune [SIDE_GUARD_CM], [BYPASS_MS], and the turn sizes (`avoid_turn_deg` in ai_model.py) from the CSV logs in `laptop_server/logs/`.

## 11. Link
Dashboard "car online (ms)" should stay under ~300 ms. Pull the hotspot: the car must stop within ~1 s; reconnect: state is FAIL_SAFE until you re-select a mode.

## 12. Left/right mirror checklist (anything that can be swapped)
| Part | Quick test | Fix |
|---|---|---|
| Motor channels / polarity | console `w` | `MOTOR_SWAP_SIDES`, `MOTOR_INVERT_LEFT/RIGHT` |
| Servo scan | console `s`: "LEFT" must look left | `SERVO_INVERT` |
| Left / right ultrasonic | console `u`: put a hand near the LEFT sensor, the `L=` number must change | swap `TRIG_LEFT`<->`TRIG_RIGHT` and `ECHO_LEFT`<->`ECHO_RIGHT` |
| Encoders | console `e`: spin the LEFT wheel by hand, `L=` must count | swap `ENC_L_PIN`<->`ENC_R_PIN` |
| Phone compass | turn the car clockwise: the heading must increase | `heading_offset` |
The AI side was checked in simulation: goal on the right = positive angle = RIGHT; steer + = right; heading grows clockwise.
