RoboCar v4 🚗💨

An autonomous, GPS-guided robotic car controlled via a mobile app and powered by a local AI decision engine—working completely offline over a local Wi-Fi Hotspot without needing internet or mobile data.

🌟 Key Features

Autonomous GPS Navigation: Drives toward target waypoints selected on a live map.

Smart Obstacle Avoidance: Uses an ultrasonic sensor and servo sweep paired with a Python AI model (Decision Tree) to detect and steer around obstacles.

100% Offline Local Network: Connects the car, laptop, and phone together using a standard mobile hotspot (no cellular data required).

Mobile Control & Live Map: Includes manual driving controls, speed adjustment, live telemetry, and an instant Emergency Stop button.

Built-in Safety (Fail-Safe): Automatically stops the motors on the hardware level if an obstacle is too close or if the Wi-Fi connection drops.

🛠️ How It Works

📱 Mobile App  <───┐
                   ├──►  📶 Local Wi-Fi Hotspot  ◄───►  💻 Laptop (Python AI Server)
🚗 ESP32 Car   <───┘


The Car (firmware/gps_car_v4): An ESP32 reads the GPS, ultrasonic sensor, and wheel encoders, then sends the data to the laptop.

The Brain (laptop_server): A Python Flask server runs a lightweight AI model (ai_model.py) to decide the next move (FORWARD, LEFT, RIGHT, or STOP).

The Controller (apps): Flutter mobile apps let you switch between Manual Mode and GPS Auto Mode, track the car on a map, or hit Emergency Stop.

📂 Project Structure

robocar_v4/
├── firmware/
│   ├── gps_car_v4/       # ESP32 C++ code (motors, sensors, GPS, Wi-Fi, safety)
│   └── host_tests/       # Offline C++ unit and simulation tests
├── laptop_server/        # Python Flask backend, AI model, & web dashboard
├── apps/                 # Flutter mobile apps (car_controller & car_tracker)
├── CALIBRATION.md        # Guide to tuning motors, encoders, and sensors
└── README.md


🧰 Hardware Used

Controller: ESP32 DevKit V1

Navigation & Sensors: NEO-6M GPS, HC-SR04 Ultrasonic Sensor, Micro Servo, Wheel Encoders

Drive & Power: L298N Motor Driver, 2WD/4WD Chassis with DC Motors, 2x 18650 Li-ion Batteries

🚀 Quick Start

1. Run the Laptop Server

cd laptop_server
pip install -r requirements.txt
python server.py


(Note the local IP address shown in your terminal, e.g., 192.168.43.105)

2. Flash the ESP32

Open firmware/gps_car_v4/config.h and enter your Hotspot name, password, and the Laptop IP.

Open firmware/gps_car_v4/gps_car_v4.ino in Arduino IDE and upload it to the ESP32.

3. Connect the App

Update server_config.dart inside apps/car_controller with your Laptop IP and run the Flutter app.

Quick Browser Option: Open http://<YOUR_LAPTOP_IP>:5000/static/phone.html from your phone's browser to control the car immediately.

🧪 Testing & Calibration

Simulate without hardware: Run python sim_car.py inside laptop_server/.

Tune your car: Check CALIBRATION.md before driving outdoors to balance motor speeds and sensor thresholds.
