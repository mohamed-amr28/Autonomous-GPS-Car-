# RoboCar v4

Autonomous, GPS-guided robotic car using an ESP32 controller, a local Wi-Fi hotspot network, a Python/Flask laptop server with AI decision logic, and mobile/web interfaces for monitoring and control.

## Repository Structure

```text
robocar_v4/
├── .gitignore
├── README.md
├── CALIBRATION.md
├── firmware/
│   ├── gps_car_v4/          # Active ESP32 firmware
│   └── host_tests/          # C++ host unit, sync, and wiring tests
├── laptop_server/           # Python Flask server + AI decision engine
│   └── static/              # dashboard.html and phone.html
└── apps/                    # Flutter mobile apps
    ├── car_controller/
    └── car_tracker/
```

## Architecture Overview

1. **Network Layer**: A dedicated mobile hotspot (2.4 GHz) creates a local Wi-Fi network connecting the ESP32, laptop, and phone/app without relying on cellular data.
2. **Firmware Layer (`firmware/gps_car_v4/`)**: Reads ultrasonic, encoder, and battery inputs; executes motor and servo commands; and enforces local fail-safe behavior on link loss or critical obstacles.
3. **AI & Server Layer (`laptop_server/`)**: Receives telemetry over HTTP (`:5000`) and phone GPS/compass over HTTPS (`:5443`), runs `ai_model.py`, and serves control/status endpoints.
4. **Client Layer (`apps/` & `static/`)**: Provides manual driving, GPS navigation mode, telemetry views, and emergency stop controls.

## Setup & Usage

### 1. Laptop Server
```bash
cd laptop_server
python -m venv .venv
# Windows: .venv\Scripts\activate
# Linux/macOS: source .venv/bin/activate
pip install -r requirements.txt
python server.py
```

### 2. ESP32 Firmware
1. Connect the laptop and ESP32 to the same 2.4 GHz hotspot.
2. Open `firmware/gps_car_v4/gps_car_v4.ino` in Arduino IDE.
3. Update `firmware/gps_car_v4/config.h` with your hotspot SSID/password and laptop IP.
4. Flash the ESP32 and verify serial console output (`115200` baud) before running drive power.

### 3. Host Tests
```bash
cd firmware/host_tests
bash run_host_tests.sh
```

### 4. Mobile Apps
Review `apps/car_controller/server_config.dart` and `apps/car_tracker/server_config.dart` to match your connection mode (`useFirebase = false` for local hotspot Wi-Fi).

## Calibration & Safety
Follow `CALIBRATION.md` before autonomous runs and always test motor/fail-safe behavior with wheels off the ground first.
