#!/bin/sh
# Runs the REAL firmware modules (avoid, motors, ultrasonic, servo, encoders) on a PC against a fake clock/world/network.
# Needs only g++.   sh run_host_tests.sh
set -e
cd "$(dirname "$0")"
FW=../gps_car_v4
g++ -std=gnu++17 -Imock -I$FW -I. test_brain.cpp mock_impl.cpp $FW/avoid.cpp $FW/motors.cpp $FW/servo.cpp $FW/ultrasonic.cpp $FW/encoders.cpp $FW/battery.cpp -o /tmp/test_brain
/tmp/test_brain | grep -v '^\['
# encoder sync test needs USE_ENCODERS 1: use a temporary copy of the firmware folder
rm -rf /tmp/fw_enc && cp -r $FW /tmp/fw_enc && sed -i 's/#define USE_ENCODERS 0/#define USE_ENCODERS 1/' /tmp/fw_enc/config.h
g++ -std=gnu++17 -Imock -I/tmp/fw_enc -I. test_sync.cpp mock_impl.cpp /tmp/fw_enc/motors.cpp /tmp/fw_enc/encoders.cpp -o /tmp/test_sync
/tmp/test_sync | grep -v '^\['

# wiring flags: run the same test with the default config and with each flag switched on
for combo in "0 0 0" "1 0 0" "0 1 0" "0 0 1" "1 1 1"; do
  set -- $combo
  rm -rf /tmp/fw_wire && cp -r $FW /tmp/fw_wire
  sed -i "s/#define MOTOR_SWAP_SIDES 0/#define MOTOR_SWAP_SIDES $1/; s/#define MOTOR_INVERT_LEFT 0/#define MOTOR_INVERT_LEFT $2/; s/#define MOTOR_INVERT_RIGHT 0/#define MOTOR_INVERT_RIGHT $3/" /tmp/fw_wire/config.h
  g++ -std=gnu++17 -Imock -I/tmp/fw_wire -I. test_wiring.cpp mock_impl.cpp /tmp/fw_wire/motors.cpp /tmp/fw_wire/encoders.cpp -o /tmp/test_wiring
  printf "swap=%s invL=%s invR=%s : " $1 $2 $3; /tmp/test_wiring | grep -E "FAILED|PASSED"
done
