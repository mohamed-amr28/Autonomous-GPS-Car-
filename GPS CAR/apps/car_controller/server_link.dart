// server_link.dart
// How the controller app talks to the LAPTOP SERVER (server.py). This replaces both the Firebase polling and the
// Bluetooth link: the laptop now runs the AI, receives the car phone's GPS + compass, and drives the car.
//   GET  http://<laptop>/app/status    everything the screen needs (position, heading, sensors, state, battery)
//   POST http://<laptop>/app/control   mode, manual drive, destination, emergency stop
// Needs only packages the app already uses: http, shared_preferences.

import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

import 'esp_link.dart';
import 'server_config.dart';


class LaptopLink {
  String _lan = defaultServerAddress;
  static const Duration _timeout = Duration(milliseconds: 1500);
  static const Duration _fbTimeout = Duration(seconds: 4);

  /// What the app shows on the pill: "Firebase" or the laptop's <ip>:<port>.
  String get address => useFirebase ? 'Firebase' : _lan;

  Future<void> load() async {
    try {
      final p = await SharedPreferences.getInstance();
      _lan = p.getString('server') ?? defaultServerAddress;
    } catch (_) {}
  }

  /// Wi-Fi mode: looks for the laptop on the Wi-Fi (UDP broadcast) and remembers it. True when found.
  Future<bool> autoFind() async {
    if (useFirebase) return false;
    final a = await discoverServer();
    if (a == null) return false;
    await save(a);
    return true;
  }

  Future<void> save(String a) async {
    _lan = a;
    try {
      final p = await SharedPreferences.getInstance();
      await p.setString('server', a);
    } catch (_) {}
  }

  /// The laptop's full status, or null when the laptop cannot be reached.
  Future<Map<String, dynamic>?> status() => useFirebase ? _fbStatus() : _lanStatus();

  /// Sends one control message. Returns {"ok":true,...} or {"error":"..."}.
  Future<Map<String, dynamic>> control(Map<String, dynamic> body) =>
      useFirebase ? _fbControl(body) : _lanControl(body);

  // ------------------------------------------------------------------ Wi-Fi (direct to the laptop)
  Future<Map<String, dynamic>?> _lanStatus() async {
    final res = await http.get(Uri.http(_lan, '/app/status')).timeout(_timeout);
    if (res.statusCode != 200) return null;
    final j = jsonDecode(res.body);
    return j is Map<String, dynamic> ? j : null;
  }

  Future<Map<String, dynamic>> _lanControl(Map<String, dynamic> body) async {
    try {
      final res = await http
          .post(Uri.http(_lan, '/app/control'),
          headers: {'Content-Type': 'application/json'}, body: jsonEncode(body))
          .timeout(_timeout);
      final j = jsonDecode(res.body);
      return j is Map<String, dynamic> ? j : {'error': 'Unreadable reply from the laptop'};
    } catch (_) {
      return {'error': "Can't reach the laptop"};
    }
  }

  // ------------------------------------------------------------------ Firebase (the laptop reads/writes the same database)
  Uri _fb(String path) => Uri.parse('$firebaseUrl/$firebaseRoot/$path.json');

  Object? _lastSeq;
  DateTime _seqChanged = DateTime.now();
  bool _alive = false;

  // The laptop writes robocar/status twice a second with a counter "seq". A frozen counter = the laptop is offline,
  // so an old status left in the database is never shown as live.
  Future<Map<String, dynamic>?> _fbStatus() async {
    final res = await http.get(_fb('status')).timeout(_fbTimeout);
    if (res.statusCode != 200 || res.body == 'null') return null;
    final j = jsonDecode(res.body);
    if (j is! Map<String, dynamic>) return null;
    final seq = j['seq'];
    if (_lastSeq == null) {
      _lastSeq = seq; // first look: remember the counter, judge on the next one
      _seqChanged = DateTime.now();
      return null;
    }
    if (seq != _lastSeq) {
      _lastSeq = seq;
      _seqChanged = DateTime.now();
      _alive = true;
    }
    if (DateTime.now().difference(_seqChanged).inSeconds > 6) _alive = false;
    return _alive ? j : null;
  }

  static const Set<String> _important = {'mode', 'dest', 'home', 'dest_here', 'home_here', 'estop', 'estop_release', 'calib'};

  // Every command is added to robocar/cmds (a queue, so an emergency stop can never be overwritten by the next
  // drive command). The laptop deletes what it handled and answers important ones in robocar/ack.
  Future<Map<String, dynamic>> _fbControl(Map<String, dynamic> body) async {
    try {
      final important = body.keys.any(_important.contains);
      final msg = {
        'body': body,
        't': {'.sv': 'timestamp'}, // Firebase's own clock: the laptop drops commands older than 3 s
        if (important) 'ack': true,
      };
      final res = await http.post(_fb('cmds'), body: jsonEncode(msg)).timeout(_fbTimeout);
      if (res.statusCode != 200) return {'error': 'Database error ${res.statusCode}. Check the Firebase rules.'};
      if (!important) return {'ok': true};
      final key = (jsonDecode(res.body) as Map)['name'];
      final until = DateTime.now().add(const Duration(seconds: 6));
      while (DateTime.now().isBefore(until)) {
        await Future.delayed(const Duration(milliseconds: 250));
        final r = await http.get(_fb('ack')).timeout(_fbTimeout);
        if (r.statusCode != 200 || r.body == 'null') continue;
        final a = jsonDecode(r.body);
        if (a is Map && a['key'] == key) {
          return a['ok'] == true ? {'ok': true} : {'error': (a['error'] ?? 'The laptop refused the command').toString()};
        }
      }
      return {'error': 'The laptop did not answer. Is server.py running and online?'};
    } catch (_) {
      return {'error': "Can't reach the database. Check the internet connection."};
    }
  }
}

const Set<String> _busyPhases = {'SCAN', 'WAIT', 'TURN', 'SETTLE', 'BACK', 'BYPASS', 'BLOCKED'};

/// Turns the laptop status into the car status the screen already knows how to draw.
EspStatus? statusFromServer(Map<String, dynamic> j) {
  final s = j['sensors'];
  if (s is! Map) return null;
  int cm(Object? v) => v is num ? v.round() : 200;
  final last = j['last_cmd'];
  final cmd = (last is Map ? last['cmd'] : null)?.toString() ?? 'STOP';
  const letters = {'FORWARD': 'F', 'REVERSE': 'B', 'LEFT': 'L', 'RIGHT': 'R'};
  final bat = j['battery_v'];
  return EspStatus(
    front: cm(s['front']),
    rear: cm(s['rear']),
    left: cm(s['left']),
    right: cm(s['right']),
    battery: bat is num ? bat.toDouble() : 0,
    acting: letters[cmd] ?? 'S',
    avoiding: _busyPhases.contains((j['phase'] ?? 'DRIVE').toString()), // the car is stopping / looking / turning by itself
    calibrating: false,
  );
}
