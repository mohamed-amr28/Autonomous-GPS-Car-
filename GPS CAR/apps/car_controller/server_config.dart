// server_config.dart  - IDENTICAL file in car_tracker and car_controller: one place for the laptop address.
// Both apps talk to the SAME laptop server (server.py). Edit the address here once and copy this file to both apps,
// or do nothing: the apps find the laptop by themselves (UDP broadcast) whenever they cannot reach it.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

/// HOW THE APPS REACH THE LAPTOP AI. One switch for both apps:
///  true  = through your Firebase database, as your old apps did (needs internet on both phones and on the laptop;
///          about 0.3-1 s of delay; the laptop joins the same database: `python server.py` does it by itself).
///  false = directly over the hotspot Wi-Fi (no internet, about 20 ms; the apps find the laptop automatically).
const bool useFirebase = true;

/// Your Firebase Realtime Database (same one the old apps used). The tracker still writes car/location;
/// the controller and the laptop talk through robocar/... in the same database.
const String firebaseUrl = 'https://car-nav-45757-default-rtdb.firebaseio.com';
const String firebaseRoot = 'robocar';

/// Wi-Fi mode only: fallback laptop address <ip>:<port>, as printed by server.py.
const String defaultServerAddress = '192.168.43.100:5000';

/// Asks the local Wi-Fi "who is the RoboCar server?". server.py answers "ROBOCAR:<ip>:<port>".
/// Returns "<ip>:<port>" or null when nobody answered (server not running, or the hotspot blocks
/// phone-to-laptop traffic, "AP isolation"). [target] is only changed for tests.
Future<String?> discoverServer({
  Duration timeout = const Duration(seconds: 2),
  String target = '255.255.255.255',
  int port = 5005,
}) async {
  RawDatagramSocket? sock;
  try {
    sock = await RawDatagramSocket.bind(InternetAddress.anyIPv4, 0);
    sock.broadcastEnabled = true;
    final found = Completer<String?>();
    final sub = sock.listen((e) {
      if (e != RawSocketEvent.read) return;
      final d = sock?.receive();
      if (d == null) return;
      final t = utf8.decode(d.data, allowMalformed: true).trim();
      if (t.startsWith('ROBOCAR:') && !found.isCompleted) found.complete(t.substring(8));
    });
    final msg = utf8.encode('ROBOCAR_WHO');
    for (var i = 0; i < 3 && !found.isCompleted; i++) {
      sock.send(msg, InternetAddress(target), port);
      await Future.delayed(const Duration(milliseconds: 250));
    }
    final r = await found.future.timeout(timeout, onTimeout: () => null);
    await sub.cancel();
    return r;
  } catch (_) {
    return null;
  } finally {
    sock?.close();
  }
}
