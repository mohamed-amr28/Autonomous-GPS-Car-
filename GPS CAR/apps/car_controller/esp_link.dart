// esp_link.dart
// How the controller app talks to the car (gps_car_v2 firmware, over Bluetooth, see ble_link.dart) and decides
// where to steer. Pure Dart (no packages), so it can be tested on its own.
//
// The car runs a small web server:
//   GET http://<car address>/c?d=F&s=153     one letter (F B L R S) and speed 0..255
//   The reply is a JSON status with the sensors, for example:
//   {"fix":1,"lat":31.198566,"lon":29.938985,"sats":7,"hdg":58.0,"cmp":1,
//    "f":120,"b":200,"l":45,"r":33,"bat":11.8,"act":"F","obs":0,"cal":0}
// The car stops by itself if no letter arrives for 0.6 s, so the app keeps
// sending the current letter about five times a second.
// The GPS and compass fields of the reply (fix, lat, lon, sats, hdg, cmp, cal)
// are ignored: the location and direction come from the car phone via Firebase.

import 'dart:convert';

/// Speed in percent (0..100) -> the 0..255 value the car expects in "s".
int pctToSpeed(int pct) => (pct.clamp(0, 100) * 255 / 100).round();

/// The address of one command, for example http://192.168.43.57/c?d=F&s=153
/// The destination is optional: the car only prints it in its Serial Monitor.
Uri commandUri(
    String host,
    String letter,
    int pct, {
      double? destLat,
      double? destLon,
      bool clearDest = false,
    }) {
  final q = <String, String>{'d': letter, 's': '${pctToSpeed(pct)}'};
  if (destLat != null && destLon != null) {
    q['tlat'] = destLat.toStringAsFixed(6);
    q['tlon'] = destLon.toStringAsFixed(6);
  }
  if (clearDest) q['tclr'] = '1';
  return Uri.http(host, '/c', q);
}

/// The same command as one line of text for Bluetooth, for example
/// d=F&s=153&tlat=31.198566&tlon=29.938985  (the car adds the line end itself).
String commandText(
    String letter,
    int pct, {
      double? destLat,
      double? destLon,
      bool clearDest = false,
    }) {
  final q = <String, String>{'d': letter, 's': '${pctToSpeed(pct)}'};
  if (destLat != null && destLon != null) {
    q['tlat'] = destLat.toStringAsFixed(6);
    q['tlon'] = destLon.toStringAsFixed(6);
  }
  if (clearDest) q['tclr'] = '1';
  return q.entries.map((e) => '${e.key}=${e.value}').join('&');
}

/// What the car reports about itself.
class EspStatus {
  const EspStatus({
    required this.front,
    required this.rear,
    required this.left,
    required this.right,
    required this.battery,
    required this.acting,
    required this.avoiding,
    required this.calibrating,
  });

  final int front; // cm, 200 or more = nothing near
  final int rear;
  final int left;
  final int right;
  final double battery; // volts
  final String acting; // the letter the car really executes (may differ from the one sent)
  final bool avoiding; // the car reports an obstacle and handles it by itself (steers around, or stops)
  final bool calibrating; // compass calibration spin, the car ignores letters
}

/// Reads the reply of the car. Returns null when it is not a status.
EspStatus? parseStatus(String body) {
  try {
    final j = jsonDecode(body);
    if (j is! Map) return null;
    if (j['f'] == null || j['b'] == null || j['l'] == null || j['r'] == null) {
      return null;
    }
    int i(Object? v) => (v as num).round();
    final act = (j['act'] ?? 'S').toString();
    return EspStatus(
      front: i(j['f']),
      rear: i(j['b']),
      left: i(j['l']),
      right: i(j['r']),
      battery: ((j['bat'] ?? 0) as num).toDouble(),
      acting: act.isEmpty ? 'S' : act[0],
      avoiding: ((j['obs'] ?? 0) as num) != 0,
      calibrating: ((j['cal'] ?? 0) as num) != 0,
    );
  } catch (_) {
    return null;
  }
}

/// The next thing to tell the car in Auto mode.
class NavOut {
  const NavOut(
      this.letter,
      this.pct,
      this.ms,
      this.info, {
        this.arrived = false,
      });

  final String letter; // F, L, R or S
  final int pct; // speed in percent
  final int ms; // how long to keep sending this letter before falling back to S
  final String info; // text for the screen
  final bool arrived;
}

/// Decides the letter from where the car is, where it faces and where the pin
/// is. Called about once a second, when new data arrives from the car phone.
///
/// While the car steers around an obstacle itself, the app keeps saying
/// forward and does not interrupt it with turns or stops.
NavOut decideNav({
  required double distM, // metres to the pin
  required double bearingDeg, // direction from the car to the pin, 0..360
  required double? headingDeg, // direction the car faces, 0..360
  required bool carPhoneOnline,
  required bool linkOk,
  required double accuracyM,
  required bool carAvoiding,
  double arriveM = 4,
  double turnThresholdDeg = 15,
  double maxAccuracyM = 25,
  int forwardPct = 60,
  int turnPct = 50,
  int forwardMs = 1500,
  int turnMs = 250,
}) {
  if (!carPhoneOnline) {
    return const NavOut('S', 0, 0, 'The car phone went offline, so the car is stopped.');
  }
  if (!linkOk) {
    return const NavOut('S', 0, 0, 'No link to the car, so it is stopped.');
  }
  if (distM <= arriveM) {
    return const NavOut('S', 0, 0, '', arrived: true);
  }
  if (accuracyM > maxAccuracyM) {
    return NavOut('S', 0, 0,
        'GPS accuracy is ${accuracyM.round()} m, waiting for a better fix.');
  }
  final h = headingDeg;
  if (h == null) {
    return const NavOut('S', 0, 0, 'The car phone is not sending a compass heading.');
  }
  if (carAvoiding) {
    return NavOut('F', forwardPct, forwardMs,
        'The car is handling an obstacle by itself.');
  }

  final err = ((bearingDeg - h + 540) % 360) - 180; // -180..180, positive = pin is to the right
  final info =
      'Bearing ${bearingDeg.round()}°, heading ${h.round()}°, off by ${err.round()}°';
  if (err.abs() < turnThresholdDeg) {
    return NavOut('F', forwardPct, forwardMs, info);
  }
  return NavOut(err > 0 ? 'R' : 'L', turnPct, turnMs, info);
}
