import 'dart:async';
import 'dart:convert';
import 'dart:math';
import 'dart:ui';

import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:http/http.dart' as http;
import 'package:latlong2/latlong.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'esp_link.dart';
import 'server_config.dart';
import 'server_link.dart';

// ====================== SETTINGS ======================
// The LAPTOP server (runs the AI, gets the car phone's GPS + compass, drives the car).
// Its address (laptop IP:5000, printed by server.py) is set in server_link.dart and can be changed in the app:
// tap the car pill at the top. No internet and no Firebase are needed any more.

// (old Wi-Fi setting, not used any more: the car is found over Bluetooth by its name "GPSCar".)
// The car's own network is 192.168.4.1. On the phone hotspot the car gets
// another address (the ESP32 prints it in the Serial Monitor as "Car address").
// You can change it in the app: tap the "Car link" pill. It is remembered.
const String defaultCarAddress = '192.168.4.1';

// The car counts as "arrived" inside this radius (phone GPS is only ~3-10 m).
const double arriveRadiusM = 4;
// Heading error (degrees) below which the car just drives forward.
const double turnThresholdDeg = 15;
// Positions worse than this are ignored and the car is told to stop.
const double maxAccuracyM = 25;
// Auto mode: speed going forward and speed while turning (percent).
const int autoSpeedPct = 60;
const int autoTurnPct = 50;
// Auto mode: each turn is a short pulse (ms), then the app waits for the next position.
const int turnPulseMs = 250;
// The car stops by itself if no letter arrives for 0.6 s, so one is sent this often (ms).
const int heartbeatMs = 200;

// OpenStreetMap tiles: free and no API key. The app darkens them itself.
const String mapTiles = 'https://tile.openstreetmap.org/{z}/{x}/{y}.png';
// ======================================================

const Color kInk = Color(0xFF0E1621);
const Color kPanel = Color(0xD90E1621);
const Color kSurface = Color(0xFF1C2A3B);
const Color kCar = Color(0xFF4CC9F0);
const Color kDest = Color(0xFFFFB703);
const Color kStop = Color(0xFFFF5D5D);
const Color kMuted = Color(0xFF8FA3B8);
const Color kText = Color(0xFFEAF1F8);

const TextStyle kNumber = TextStyle(
  color: kText,
  fontFeatures: [FontFeature.tabularFigures()],
);

double _rad(double d) => d * pi / 180;
double _deg(double r) => r * 180 / pi;

double distanceM(LatLng a, LatLng b) {
  const r = 6371000.0;
  final dLat = _rad(b.latitude - a.latitude);
  final dLon = _rad(b.longitude - a.longitude);
  final h = pow(sin(dLat / 2), 2) +
      cos(_rad(a.latitude)) * cos(_rad(b.latitude)) * pow(sin(dLon / 2), 2);
  return 2 * r * atan2(sqrt(h), sqrt(1 - h));
}

double bearingDeg(LatLng a, LatLng b) {
  final dLon = _rad(b.longitude - a.longitude);
  final y = sin(dLon) * cos(_rad(b.latitude));
  final x = cos(_rad(a.latitude)) * sin(_rad(b.latitude)) -
      sin(_rad(a.latitude)) * cos(_rad(b.latitude)) * cos(dLon);
  return (_deg(atan2(y, x)) + 360) % 360;
}

String cardinal(double h) {
  const d = ['N', 'NE', 'E', 'SE', 'S', 'SW', 'W', 'NW'];
  return d[(((h + 22.5) % 360) ~/ 45)];
}

// The only letters the car understands.
String letterName(String l) {
  switch (l) {
    case 'F':
      return 'Forward';
    case 'B':
      return 'Back';
    case 'L':
      return 'Left';
    case 'R':
      return 'Right';
    case 'S':
      return 'Stop';
    default:
      return 'Nothing sent yet';
  }
}

Color letterColor(String l) {
  switch (l) {
    case 'S':
      return kStop;
    case 'L':
    case 'R':
      return kDest;
    case 'F':
    case 'B':
      return kCar;
    default:
      return kMuted;
  }
}

enum DriveMode { auto, manual }

// One group of identical letters in the "sent" history, e.g. F 60% x12.
class _SentEntry {
  _SentEntry(this.letter, this.pct, this.time);
  final String letter;
  final int pct; // speed in percent that went with the letter
  DateTime time;
  int count = 1;
  bool? ok; // null while sending, true when the car answered, false if it did not
}

void main() => runApp(const ControllerApp());

class ControllerApp extends StatelessWidget {
  const ControllerApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Car Controller',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        useMaterial3: true,
        brightness: Brightness.dark,
        colorScheme:
        ColorScheme.fromSeed(seedColor: kCar, brightness: Brightness.dark),
        scaffoldBackgroundColor: kInk,
      ),
      home: const ControllerPage(),
    );
  }
}

class ControllerPage extends StatefulWidget {
  const ControllerPage({super.key});

  @override
  State<ControllerPage> createState() => _ControllerPageState();
}

class _ControllerPageState extends State<ControllerPage> {
  final MapController _map = MapController();
  bool _mapReady = false;
  Timer? _timer; // Firebase, once a second
  Timer? _linkTimer; // the car, five times a second
  bool _polling = false;
  bool _linkBusy = false;

  DriveMode _mode = DriveMode.auto;
  double _speedPct = 50; // manual speed, 10..100

  // Car phone data from Firebase (location and direction)
  LatLng? _car;
  double? _heading;
  double _speedMs = 0;
  double _accuracy = 0;
  int _lastTs = 0;
  bool _newData = false;
  DateTime _lastTsChange = DateTime.fromMillisecondsSinceEpoch(0);
  bool _online = false;
  String _error = '';

  // The car itself (web server on the ESP32)
  final LaptopLink _srv = LaptopLink(); // the laptop server (AI); it talks to the car
  EspStatus? _status;
  bool _linkOk = false;
  String _linkError = '';
  String _srvState = 'MANUAL'; // laptop state: MANUAL, AUTO, EMERGENCY_STOP, FAIL_SAFE ...
  DateTime _navStartedAt = DateTime.fromMillisecondsSinceEpoch(0);
  DateTime _lastDiscover = DateTime.fromMillisecondsSinceEpoch(0);

  // The letter the app wants the car to follow, and until when
  String _wantLetter = 'S';
  int _wantPct = 0;
  DateTime _wantUntil = DateTime.fromMillisecondsSinceEpoch(0);

  // Destination and trip
  LatLng? _dest;
  bool _clearDestOnCar = false;
  bool _navigating = false;
  bool _arrived = false;
  DateTime? _tripStart;
  DateTime? _tripEnd;
  double _tripDistM = 0;
  final List<LatLng> _trail = [];
  bool _follow = true;
  String _navInfo = '';

  // Letters sent to the car
  final List<_SentEntry> _sentLog = [];
  int _sentTotal = 0;
  int _lastMoveSpeed = 0;
  String _sentRaw = '';

  bool get _tripActive => _tripStart != null && _tripEnd == null;

  @override
  void initState() {
    super.initState();
    _srv.load(); // remembered laptop address
    _tick();
    _timer = Timer.periodic(const Duration(milliseconds: 500), (_) => _tick());
    _linkTimer = Timer.periodic(
      const Duration(milliseconds: heartbeatMs),
          (_) => _heartbeat(),
    );
  }

  @override
  void dispose() {
    _timer?.cancel();
    _linkTimer?.cancel();
    _map.dispose();
    super.dispose();
  }

  // ------------------------------------------- car phone data (Firebase)

  Future<void> _tick() async {
    if (_polling) return;
    _polling = true;
    Map<String, dynamic>? j;
    try {
      j = await _srv.status();
    } catch (_) {
      j = null;
    }
    if (j == null) {
      _error = useFirebase
          ? "Can't see the laptop through Firebase. Internet on? Is server.py running (with internet)?"
          : "Can't reach the laptop at ${_srv.address}. Same Wi-Fi? Is server.py running?";
      _linkOk = false;
      _linkError = _error;
      if (DateTime.now().difference(_lastDiscover).inSeconds >= 10) {
        _lastDiscover = DateTime.now();
        _srv.autoFind(); // the laptop IP changes between hotspot sessions: look for it again
      }
    } else {
      _applyServer(j);
    }
    _polling = false;
    _online = DateTime.now().difference(_lastTsChange).inSeconds < 5;
    if (mounted) setState(() {});
  }

  // One status message from the laptop: car phone position + heading, car sensors, state.
  void _applyServer(Map<String, dynamic> j) {
    final ph = (j['phone'] is Map) ? (j['phone'] as Map).cast<String, dynamic>() : <String, dynamic>{};
    final link = (j['link'] is Map) ? (j['link'] as Map).cast<String, dynamic>() : <String, dynamic>{};
    _srvState = (j['state'] ?? 'MANUAL').toString();
    _linkOk = link['connected'] == true;
    _linkError = _linkOk
        ? ''
        : 'The car is not talking to the laptop. Check its power, its Wi-Fi and SERVER_IP.';
    final st = statusFromServer(j);
    if (st != null) _status = st;
    if (ph['gps_valid'] == true && ph['lat'] != null && ph['lng'] != null) {
      _applyLocation({
        'lat': ph['lat'],
        'lon': ph['lng'],
        'accuracy': ph['acc_m'],
        'speed': ph['speed_ms'],
        'heading': ph['heading_deg'],
        'ts': ph['ts_ms'],
      });
      _error = '';
    } else {
      _heading = (ph['heading_deg'] as num?)?.toDouble();
      _error = ph['ts_ms'] == null
          ? 'No location yet. Start sending in the car phone app.'
          : 'The car phone has no usable GPS fix (go outside; accuracy must be under 25 m).';
    }
    _syncNav(j);
  }

  // The laptop AI drives in Auto mode. The app only follows its state.
  void _syncNav(Map<String, dynamic> j) {
    if (!_navigating) return;
    if (DateTime.now().difference(_navStartedAt).inSeconds < 2) return; // the Go request may still be in flight
    if (_srvState == 'AUTO') {
      final lc = (j['last_cmd'] is Map) ? (j['last_cmd'] as Map) : const {};
      final nav = (j['nav'] is Map) ? (j['nav'] as Map) : const {};
      final ang = nav['angle_diff_deg'];
      _navInfo = '${lc['reason'] ?? ''}${ang is num ? ' (off by ${ang.round()}°)' : ''}';
      return;
    }
    _navigating = false;
    _tripEnd = DateTime.now();
    _navInfo = '';
    if (j['event'] == 'ARRIVED') _arrived = true;
  }

  void _applyLocation(Map<String, dynamic> d) {
    final lat = (d['lat'] as num?)?.toDouble();
    final lon = (d['lon'] as num?)?.toDouble();
    if (lat == null || lon == null) return;

    final ts = (d['ts'] as num?)?.toInt() ?? 0;
    if (ts != _lastTs) {
      _lastTs = ts;
      _lastTsChange = DateTime.now();
      _newData = true;
    }

    final p = LatLng(lat, lon);
    _accuracy = (d['accuracy'] as num?)?.toDouble() ?? 0;
    _speedMs = (d['speed'] as num?)?.toDouble() ?? 0;
    _heading = (d['heading'] as num?)?.toDouble();

    if (_accuracy <= maxAccuracyM &&
        (_trail.isEmpty || distanceM(_trail.last, p) > 1.5)) {
      if (_tripActive && _trail.isNotEmpty) {
        _tripDistM += distanceM(_trail.last, p);
      }
      _trail.add(p);
      if (_trail.length > 3000) _trail.removeAt(0);
    }

    final first = _car == null;
    _car = p;
    if (_mapReady && (first || _follow)) {
      _map.move(p, first ? 17 : _map.camera.zoom);
    }
  }

  // ------------------------------------------ the car (web server on ESP32)

  // Says what the car should do from now on. The heartbeat keeps sending it.
  void _want(String letter, int pct, int ms) {
    _wantLetter = letter;
    _wantPct = pct;
    _wantUntil = DateTime.now().add(Duration(milliseconds: ms));
    _heartbeat();
  }

  // Five times a second: send the current letter. When nothing is wanted it
  // sends S, which also keeps the link alive and brings the sensor readings.
  Future<void> _heartbeat() async {
    if (_mode == DriveMode.auto) return; // in Auto the laptop AI drives, the app sends nothing
    if (_linkBusy) return;
    _linkBusy = true;
    final active = DateTime.now().isBefore(_wantUntil);
    final letter = active ? _wantLetter : 'S';
    await _sendToCar(letter, letter == 'S' ? 0 : _wantPct);
    _linkBusy = false;
  }

  Future<void> _sendToCar(String letter, int pct) async {
    final now = DateTime.now();
    _sentTotal++;
    if (letter != 'S' && pct > 0) _lastMoveSpeed = pct;

    _SentEntry entry;
    if (_sentLog.isNotEmpty &&
        _sentLog.last.letter == letter &&
        _sentLog.last.pct == pct) {
      entry = _sentLog.last;
      entry.count++;
      entry.time = now;
      entry.ok = null;
    } else {
      entry = _SentEntry(letter, pct, now);
      _sentLog.add(entry);
      if (_sentLog.length > 30) _sentLog.removeAt(0);
    }

    const names = {'F': 'FORWARD', 'B': 'REVERSE', 'L': 'LEFT', 'R': 'RIGHT', 'S': 'STOP'};
    final body = <String, dynamic>{
      'manual': {'cmd': names[letter] ?? 'STOP', 'speed_pct': pct < 10 ? 10 : pct},
    };
    if (_srvState != 'MANUAL' && _srvState != 'EMERGENCY_STOP') body['mode'] = 'MANUAL';
    _sentRaw = 'laptop ${jsonEncode(body)}';

    if (_srvState == 'EMERGENCY_STOP') {
      if (letter == 'S') {
        entry.ok = true; // stay stopped, nothing to send
        if (mounted) setState(() {});
        return;
      }
      // a deliberate drive command after an emergency stop releases the latch
      await _srv.control({'estop_release': true});
      _srvState = 'MANUAL';
    }
    final r = await _srv.control(body);
    entry.ok = r['ok'] == true;
    if (r['ok'] != true) _linkError = (r['error'] ?? 'The laptop refused the command').toString();
    if (mounted) setState(() {});
  }

  void _toast(String m) {
    if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(m)));
  }

  // Tap on the car pill: change the laptop address (remembered).
  Future<void> _connectCar() async {
    if (useFirebase) {
      _toast('Connected through Firebase ($firebaseUrl). Change useFirebase in server_config.dart for direct Wi-Fi.');
      return;
    }
    final ctl = TextEditingController(text: _srv.address);
    final v = await showDialog<String>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('Laptop server address'),
        content: TextField(
          controller: ctl,
          autofocus: true,
          keyboardType: TextInputType.url,
          decoration: const InputDecoration(hintText: '192.168.43.100:5000'),
        ),
        actions: [
          TextButton(
            onPressed: () async {
              final a = await discoverServer();
              if (a != null) ctl.text = a;
            },
            child: const Text('Find'),
          ),
          TextButton(onPressed: () => Navigator.pop(c), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(c, ctl.text.trim()), child: const Text('Save')),
        ],
      ),
    );
    if (v != null && v.isNotEmpty) {
      await _srv.save(v);
      _tick();
    }
  }

  // ---------------------------------------------------------- navigation

  void _setDestination(LatLng p) {
    if (_navigating) return;
    setState(() {
      _dest = p;
      _arrived = false;
    });
  }

  void _clearPin() {
    if (_navigating) return;
    setState(() {
      _dest = null;
      _arrived = false;
      _clearDestOnCar = true;
    });
  }

  // Auto mode: the laptop AI steers (GPS bearing, decision tree, fuzzy speed, obstacle scan).
  // Go sends the pin and switches the laptop to AUTO. Stop is a latched emergency stop on the laptop.
  Future<void> _startNav() async {
    final car = _car;
    final dest = _dest;
    if (car == null || dest == null) return;
    if (_srvState == 'EMERGENCY_STOP') await _srv.control({'estop_release': true});
    final r = await _srv.control({
      'dest': {'lat': dest.latitude, 'lng': dest.longitude},
      'speed_pct': autoSpeedPct,
      'mode': 'AUTO',
    });
    if (r['ok'] != true) {
      _toast('Could not start: ${r['error'] ?? 'unknown error'}');
      return;
    }
    _srvState = 'AUTO';
    _navStartedAt = DateTime.now();
    _tripStart = DateTime.now();
    _tripEnd = null;
    _tripDistM = 0;
    _arrived = false;
    _navigating = true;
    _trail.clear();
    _trail.add(car);
    setState(() {});
  }

  void _emergencyStop() {
    if (_navigating) _tripEnd = DateTime.now();
    setState(() {
      _navigating = false;
      _navInfo = '';
    });
    _wantLetter = 'S';
    _wantPct = 0;
    _wantUntil = DateTime.fromMillisecondsSinceEpoch(0);
    _srvState = 'EMERGENCY_STOP';
    _srv.control({'estop': true});
  }

  void _setMode(DriveMode m) {
    if (m == _mode) return;
    if (_navigating) _tripEnd = DateTime.now();
    setState(() {
      _mode = m;
      _navigating = false;
      _navInfo = '';
    });
    _srv.control({'mode': 'MANUAL'}).then((r) {
      if (r['ok'] == true) _srvState = 'MANUAL';
    });
    _want('S', 0, 0);
  }

  // --------------------------------------------------------------- manual

  void _setSpeed(double v) {
    setState(() => _speedPct = v);
    // A button is being held: the new speed goes out with the next letter.
    if (_mode == DriveMode.manual &&
        _wantLetter != 'S' &&
        DateTime.now().isBefore(_wantUntil)) {
      _wantPct = v.round();
    }
  }

  void _holdStart(String cmd) {
    if (!_tripActive) {
      _tripStart = DateTime.now();
      _tripEnd = null;
      _tripDistM = 0;
      _arrived = false;
      _trail.clear();
      if (_car != null) _trail.add(_car!);
    }
    _want(cmd, _speedPct.round(), 3600000); // until the button is released
    setState(() {});
  }

  void _holdEnd() {
    _want('S', 0, 0);
    setState(() {});
  }

  void _resetTrip() {
    setState(() {
      _tripStart = null;
      _tripEnd = null;
      _tripDistM = 0;
      _trail.clear();
    });
  }

  // -------------------------------------------------------------- display

  String get _elapsed {
    final s = _tripStart;
    if (s == null) return '00:00';
    final d = (_tripEnd ?? DateTime.now()).difference(s);
    String two(int n) => n.toString().padLeft(2, '0');
    if (d.inHours > 0) {
      return '${d.inHours}:${two(d.inMinutes % 60)}:${two(d.inSeconds % 60)}';
    }
    return '${two(d.inMinutes)}:${two(d.inSeconds % 60)}';
  }

  String get _distText {
    final c = _car;
    final d = _dest;
    if (c == null || d == null) return '-';
    final m = distanceM(c, d);
    return m < 1000 ? '${m.round()} m' : '${(m / 1000).toStringAsFixed(2)} km';
  }

  String _ago(DateTime t) {
    final ms = DateTime.now().difference(t).inMilliseconds;
    if (ms < 1000) return 'just now';
    final s = ms ~/ 1000;
    if (s < 60) return '$s s ago';
    return '${s ~/ 60} min ago';
  }

  @override
  Widget build(BuildContext context) {
    final pad = MediaQuery.of(context).padding;
    final screenH = MediaQuery.of(context).size.height;

    return Scaffold(
      body: Stack(
        children: [
          FlutterMap(
            mapController: _map,
            options: MapOptions(
              initialCenter: const LatLng(31.2001, 29.9187),
              initialZoom: 15,
              maxZoom: 19,
              onMapReady: () => _mapReady = true,
              onTap: (tapPosition, point) => _setDestination(point),
              onPositionChanged: (camera, hasGesture) {
                if (hasGesture && _follow) setState(() => _follow = false);
              },
            ),
            children: [
              TileLayer(
                urlTemplate: mapTiles,
                userAgentPackageName: 'com.example.car_controller',
                tileBuilder: (context, tileWidget, tile) => ColorFiltered(
                  colorFilter: const ColorFilter.matrix(<double>[
                    -0.2126, -0.7152, -0.0722, 0, 255,
                    -0.2126, -0.7152, -0.0722, 0, 255,
                    -0.2126, -0.7152, -0.0722, 0, 255,
                    0, 0, 0, 1, 0,
                  ]),
                  child: tileWidget,
                ),
              ),
              PolylineLayer(
                polylines: [
                  if (_car != null && _dest != null)
                    Polyline(
                      points: [_car!, _dest!],
                      strokeWidth: 4,
                      color: kDest,
                    ),
                  if (_trail.length > 1)
                    Polyline(
                      points: _trail,
                      strokeWidth: 12,
                      color: kCar.withAlpha(55),
                    ),
                  if (_trail.length > 1)
                    Polyline(points: _trail, strokeWidth: 4, color: kCar),
                ],
              ),
              if (_dest != null)
                CircleLayer(
                  circles: [
                    CircleMarker(
                      point: _dest!,
                      radius: arriveRadiusM,
                      useRadiusInMeter: true,
                      color: kDest.withAlpha(50),
                      borderColor: kDest,
                      borderStrokeWidth: 1.5,
                    ),
                  ],
                ),
              MarkerLayer(
                markers: [
                  if (_dest != null)
                    Marker(
                      point: _dest!,
                      width: 48,
                      height: 48,
                      alignment: Alignment.topCenter,
                      child: const Icon(
                        Icons.location_on_rounded,
                        size: 48,
                        color: kDest,
                      ),
                    ),
                  if (_car != null)
                    Marker(
                      point: _car!,
                      width: 52,
                      height: 52,
                      child: _CarMarker(heading: _heading ?? 0),
                    ),
                ],
              ),
            ],
          ),

          // Top: the two connections and the follow button
          Positioned(
            top: pad.top + 12,
            left: 12,
            right: 12,
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Flexible(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      _statusPill(),
                      const SizedBox(height: 8),
                      _linkPill(),
                    ],
                  ),
                ),
                const SizedBox(width: 12),
                _RoundButton(
                  icon: _follow
                      ? Icons.my_location_rounded
                      : Icons.location_searching_rounded,
                  active: _follow,
                  onTap: () {
                    setState(() => _follow = true);
                    final c = _car;
                    if (c != null && _mapReady) {
                      _map.move(c, max(_map.camera.zoom, 16));
                    }
                  },
                ),
              ],
            ),
          ),

          // Bottom panel
          Positioned(
            left: 12,
            right: 12,
            bottom: pad.bottom + 12,
            child: ConstrainedBox(
              constraints: BoxConstraints(maxHeight: screenH * 0.66),
              child: _Glass(
                child: SingleChildScrollView(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      _speedRow(),
                      const SizedBox(height: 12),
                      _sensorsBlock(),
                      const SizedBox(height: 10),
                      _sentBlock(),
                      const SizedBox(height: 10),
                      _chips(),
                      const SizedBox(height: 14),
                      _modeSwitch(),
                      const SizedBox(height: 14),
                      _mode == DriveMode.auto
                          ? _autoControls()
                          : _manualControls(),
                      const SizedBox(height: 10),
                      const Text(
                        'Map data © OpenStreetMap contributors',
                        textAlign: TextAlign.center,
                        style: TextStyle(fontSize: 10, color: kMuted),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  // Car phone: location and direction from Firebase
  Widget _statusPill() {
    final ok = _online && _error.isEmpty;
    final text = _error.isNotEmpty
        ? _error
        : (_online ? 'Car phone online' : 'Car phone offline');
    return _Glass(
      radius: 20,
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 10,
            height: 10,
            decoration: BoxDecoration(
              color: ok ? kCar : kStop,
              shape: BoxShape.circle,
            ),
          ),
          const SizedBox(width: 10),
          Flexible(
            child: Text(
              text,
              style: const TextStyle(
                color: kText,
                fontSize: 13,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
          if (_online && _error.isEmpty && _car != null) ...[
            const SizedBox(width: 10),
            Text(
              'GPS ±${_accuracy.round()} m',
              style: const TextStyle(color: kMuted, fontSize: 12),
            ),
          ],
        ],
      ),
    );
  }

  // The car itself: tap to change its address
  Widget _linkPill() {
    return GestureDetector(
      onTap: _connectCar,
      child: _Glass(
        radius: 20,
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 10,
              height: 10,
              decoration: BoxDecoration(
                color: _linkOk ? kCar : kStop,
                shape: BoxShape.circle,
              ),
            ),
            const SizedBox(width: 10),
            Flexible(
              child: Text(
                _linkOk ? 'Car link OK' : 'No link to the car',
                style: const TextStyle(
                  color: kText,
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
            const SizedBox(width: 10),
            Text(
              _srv.address,
              style: const TextStyle(color: kMuted, fontSize: 12),
            ),
            const SizedBox(width: 6),
            const Icon(Icons.laptop_rounded, size: 14, color: kMuted),
          ],
        ),
      ),
    );
  }

  Widget _speedRow() {
    final kmh = _speedMs * 3.6;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.end,
      children: [
        Text(
          kmh.toStringAsFixed(1),
          style: kNumber.copyWith(
            fontSize: 58,
            fontWeight: FontWeight.w200,
            height: 1,
          ),
        ),
        const SizedBox(width: 6),
        const Padding(
          padding: EdgeInsets.only(bottom: 8),
          child: Text('km/h', style: TextStyle(color: kMuted, fontSize: 14)),
        ),
        const Spacer(),
        _miniStat(_distText, 'to destination'),
        const SizedBox(width: 20),
        _miniStat(_elapsed, 'travel time'),
      ],
    );
  }

  Widget _miniStat(String value, String label) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.end,
      children: [
        Text(
          value,
          style: kNumber.copyWith(fontSize: 19, fontWeight: FontWeight.w600),
        ),
        const SizedBox(height: 2),
        Text(label, style: const TextStyle(color: kMuted, fontSize: 11)),
      ],
    );
  }

  // The four ultrasonic sensors, battery and what the car is really doing.
  Widget _sensorsBlock() {
    final st = _linkOk ? _status : null;

    Widget cell(String label, int? cm, int redBelow, int amberBelow) {
      var text = '-';
      var color = kMuted;
      if (cm != null) {
        text = cm >= 200 ? '200+' : '$cm';
        color = cm < redBelow ? kStop : (cm < amberBelow ? kDest : kCar);
      }
      return Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            text,
            style: kNumber.copyWith(
              color: color,
              fontSize: 22,
              fontWeight: FontWeight.w600,
            ),
          ),
          Text('$label, cm', style: const TextStyle(color: kMuted, fontSize: 10)),
        ],
      );
    }

    final acting = st?.acting ?? '-';
    final lowBattery = st != null && st.battery < 10.5;

    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: kSurface,
        borderRadius: BorderRadius.circular(18),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const Row(
            children: [
              Icon(Icons.sensors_rounded, size: 16, color: kMuted),
              SizedBox(width: 8),
              Text(
                'Car sensors',
                style: TextStyle(
                  color: kText,
                  fontWeight: FontWeight.w600,
                  fontSize: 13,
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Center(child: cell('front', st?.front, 30, 60)),
          const SizedBox(height: 4),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceEvenly,
            children: [
              cell('left', st?.left, 12, 30),
              const Icon(Icons.directions_car_rounded, size: 40, color: kMuted),
              cell('right', st?.right, 12, 30),
            ],
          ),
          const SizedBox(height: 4),
          Center(child: cell('rear', st?.rear, 30, 60)),
          const SizedBox(height: 10),
          Wrap(
            spacing: 8,
            runSpacing: 6,
            alignment: WrapAlignment.center,
            children: [
              _chip(
                Icons.battery_full_rounded,
                st == null ? 'Battery -' : 'Battery ${st.battery.toStringAsFixed(1)} V',
                warn: lowBattery,
              ),
              _chip(
                Icons.directions_run_rounded,
                st == null ? 'Car doing -' : 'Car doing ${letterName(acting)}',
              ),
              if (st != null && st.avoiding)
                _chip(
                  Icons.alt_route_rounded,
                  'Obstacle: the car handles it',
                  warn: true,
                ),
              if (st != null && st.calibrating)
                _chip(Icons.explore_rounded, 'Compass calibration', warn: true),
            ],
          ),
          if (!_linkOk && _linkError.isNotEmpty) ...[
            const SizedBox(height: 8),
            Text(
              _linkError,
              textAlign: TextAlign.center,
              style: const TextStyle(color: kDest, fontSize: 12),
            ),
          ],
        ],
      ),
    );
  }

  // The block that shows the letters sent to the car.
  Widget _sentBlock() {
    final last = _sentLog.isEmpty ? null : _sentLog.last;
    final letter = last?.letter ?? '-';
    final color = letterColor(letter);

    IconData statusIcon = Icons.hourglass_top_rounded;
    Color statusColor = kMuted;
    if (last != null && last.ok == true) {
      statusIcon = Icons.check_circle_rounded;
      statusColor = kCar;
    } else if (last != null && last.ok == false) {
      statusIcon = Icons.error_rounded;
      statusColor = kStop;
    }

    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: kSurface,
        borderRadius: BorderRadius.circular(18),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Container(
                width: 72,
                height: 72,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: color.withAlpha(45),
                  borderRadius: BorderRadius.circular(20),
                  border: Border.all(color: color, width: 2),
                ),
                child: Text(
                  letter,
                  style: TextStyle(
                    color: color,
                    fontSize: 44,
                    fontWeight: FontWeight.w600,
                    height: 1,
                  ),
                ),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text(
                      'Sent to the car',
                      style: TextStyle(color: kMuted, fontSize: 11),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      letterName(letter),
                      style: const TextStyle(
                        color: kText,
                        fontSize: 20,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 4),
                    if (last != null)
                      Row(
                        children: [
                          Icon(statusIcon, size: 14, color: statusColor),
                          const SizedBox(width: 6),
                          Flexible(
                            child: Text(
                              _ago(last.time),
                              style: const TextStyle(
                                color: kMuted,
                                fontSize: 12,
                              ),
                            ),
                          ),
                        ],
                      ),
                    if (_lastMoveSpeed > 0) ...[
                      const SizedBox(height: 4),
                      Row(
                        children: [
                          const Icon(Icons.speed_rounded, size: 14, color: kCar),
                          const SizedBox(width: 6),
                          Text(
                            'Speed sent: $_lastMoveSpeed%',
                            style: const TextStyle(
                              color: kCar,
                              fontSize: 12,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ],
                      ),
                    ],
                  ],
                ),
              ),
              Column(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  Text(
                    '$_sentTotal',
                    style: kNumber.copyWith(
                      fontSize: 20,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const Text(
                    'letters sent',
                    style: TextStyle(color: kMuted, fontSize: 11),
                  ),
                ],
              ),
            ],
          ),
          const SizedBox(height: 10),
          if (_sentLog.isEmpty)
            const Text(
              'The letters you send will appear here.',
              style: TextStyle(color: kMuted, fontSize: 12),
            )
          else
            SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              reverse: true,
              child: Row(
                children: [
                  for (final e in _sentLog)
                    Container(
                      margin: const EdgeInsets.only(right: 6),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 5,
                      ),
                      decoration: BoxDecoration(
                        color: letterColor(e.letter).withAlpha(40),
                        borderRadius: BorderRadius.circular(10),
                      ),
                      child: Text(
                        _chipText(e),
                        style: kNumber.copyWith(
                          color: letterColor(e.letter),
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                ],
              ),
            ),
          const SizedBox(height: 8),
          Container(
            padding: const EdgeInsets.all(8),
            decoration: BoxDecoration(
              color: kInk,
              borderRadius: BorderRadius.circular(10),
            ),
            child: Text(
              _sentRaw.isEmpty ? 'Request: nothing sent yet' : 'Request: $_sentRaw',
              style: const TextStyle(
                color: kMuted,
                fontSize: 11,
                fontFamily: 'monospace',
              ),
            ),
          ),
          const SizedBox(height: 8),
          const Text(
            'F forward   B back   L left   R right   S stop',
            style: TextStyle(color: kMuted, fontSize: 10),
          ),
        ],
      ),
    );
  }

  // Text of one chip in the history, e.g. "F 60% x12" or "S x40".
  String _chipText(_SentEntry e) {
    final base = 'FBLR'.contains(e.letter) ? '${e.letter} ${e.pct}%' : e.letter;
    return e.count > 1 ? '$base x${e.count}' : base;
  }

  Widget _chips() {
    final h = _heading;
    final car = _car;
    final dest = _dest;
    return Wrap(
      spacing: 8,
      runSpacing: 6,
      children: [
        _chip(
          Icons.explore_rounded,
          h == null ? 'No compass' : 'Heading ${h.round()}° ${cardinal(h)}',
        ),
        if (car != null && dest != null)
          _chip(
            Icons.flag_rounded,
            'Pin at ${bearingDeg(car, dest).round()}° ${cardinal(bearingDeg(car, dest))}',
          ),
        _chip(Icons.straighten_rounded, 'Trip ${_tripDistM.round()} m'),
      ],
    );
  }

  Widget _chip(IconData icon, String text, {bool warn = false}) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        color: warn ? kDest.withAlpha(40) : kInk,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 14, color: warn ? kDest : kMuted),
          const SizedBox(width: 6),
          Text(
            text,
            style: TextStyle(color: warn ? kDest : kText, fontSize: 12),
          ),
        ],
      ),
    );
  }

  Widget _modeSwitch() {
    return SegmentedButton<DriveMode>(
      showSelectedIcon: false,
      segments: const [
        ButtonSegment(
          value: DriveMode.auto,
          icon: Icon(Icons.route_rounded),
          label: Text('Auto'),
        ),
        ButtonSegment(
          value: DriveMode.manual,
          icon: Icon(Icons.gamepad_rounded),
          label: Text('Manual'),
        ),
      ],
      selected: {_mode},
      onSelectionChanged: (s) => _setMode(s.first),
    );
  }

  Widget _autoControls() {
    final d = _dest;
    if (d == null) {
      return const Padding(
        padding: EdgeInsets.symmetric(vertical: 10),
        child: Text(
          'Tap the map to set where the car should go.',
          textAlign: TextAlign.center,
          style: TextStyle(color: kMuted, fontSize: 14),
        ),
      );
    }

    final canGo = _car != null && _online && _linkOk;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (_arrived)
          Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: kCar.withAlpha(40),
              borderRadius: BorderRadius.circular(14),
            ),
            child: const Text(
              'The car arrived at the destination.',
              textAlign: TextAlign.center,
              style: TextStyle(color: kCar, fontWeight: FontWeight.w600),
            ),
          )
        else if (_navigating && _navInfo.isNotEmpty)
          Text(
            _navInfo,
            textAlign: TextAlign.center,
            style: const TextStyle(color: kMuted, fontSize: 12),
          )
        else if (!canGo)
            Text(
              !_online
                  ? 'Waiting for the car phone to come online.'
                  : 'Waiting for the link to the car.',
              textAlign: TextAlign.center,
              style: const TextStyle(color: kMuted, fontSize: 12),
            ),
        const SizedBox(height: 10),
        Row(
          children: [
            OutlinedButton.icon(
              onPressed: _navigating ? null : _clearPin,
              style: OutlinedButton.styleFrom(minimumSize: const Size(0, 54)),
              icon: const Icon(Icons.close_rounded),
              label: const Text('Clear pin'),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: _navigating
                  ? FilledButton.icon(
                onPressed: _emergencyStop,
                style: FilledButton.styleFrom(
                  backgroundColor: kStop,
                  foregroundColor: Colors.white,
                  minimumSize: const Size.fromHeight(54),
                ),
                icon: const Icon(Icons.stop_rounded),
                label: const Text('Stop'),
              )
                  : FilledButton.icon(
                onPressed: canGo ? _startNav : null,
                style: FilledButton.styleFrom(
                  backgroundColor: kCar,
                  foregroundColor: kInk,
                  minimumSize: const Size.fromHeight(54),
                ),
                icon: const Icon(Icons.play_arrow_rounded),
                label: const Text('Go'),
              ),
            ),
          ],
        ),
        const SizedBox(height: 6),
        const Text(
          'The laptop AI steers toward the pin and stops, looks and turns around obstacles.',
          textAlign: TextAlign.center,
          style: TextStyle(color: kMuted, fontSize: 11),
        ),
      ],
    );
  }

  // Slider and presets for the motor speed in manual mode.
  Widget _speedControl() {
    final pct = _speedPct.round();
    return Container(
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 10),
      decoration: BoxDecoration(
        color: kSurface,
        borderRadius: BorderRadius.circular(18),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              const Text(
                'Motor speed',
                style: TextStyle(color: kMuted, fontSize: 12),
              ),
              const Spacer(),
              Text(
                '$pct%',
                style: kNumber.copyWith(
                  fontSize: 24,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
          ),
          SliderTheme(
            data: SliderTheme.of(context).copyWith(
              activeTrackColor: kCar,
              inactiveTrackColor: kInk,
              thumbColor: kCar,
              overlayColor: kCar.withAlpha(40),
              trackHeight: 6,
            ),
            child: Slider(
              value: _speedPct,
              min: 10,
              max: 100,
              divisions: 9,
              label: '$pct%',
              onChanged: _setSpeed,
            ),
          ),
          Wrap(
            spacing: 8,
            alignment: WrapAlignment.center,
            children: [
              for (final p in const [30, 60, 100])
                ChoiceChip(
                  label: Text(
                    p == 30
                        ? 'Slow 30%'
                        : (p == 60 ? 'Medium 60%' : 'Fast 100%'),
                  ),
                  selected: pct == p,
                  showCheckmark: false,
                  selectedColor: kCar.withAlpha(70),
                  backgroundColor: kInk,
                  side: BorderSide.none,
                  labelStyle: const TextStyle(color: kText, fontSize: 12),
                  onSelected: (_) => _setSpeed(p.toDouble()),
                ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _manualControls() {
    return Column(
      children: [
        _speedControl(),
        const SizedBox(height: 14),
        _HoldButton(
          icon: Icons.keyboard_arrow_up_rounded,
          onDown: () => _holdStart('F'),
          onUp: _holdEnd,
        ),
        const SizedBox(height: 10),
        Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            _HoldButton(
              icon: Icons.keyboard_arrow_left_rounded,
              onDown: () => _holdStart('L'),
              onUp: _holdEnd,
            ),
            const SizedBox(width: 10),
            Material(
              color: kStop,
              borderRadius: BorderRadius.circular(22),
              child: InkWell(
                borderRadius: BorderRadius.circular(22),
                onTap: _emergencyStop,
                child: const SizedBox(
                  width: 68,
                  height: 68,
                  child: Icon(Icons.stop_rounded, size: 34, color: Colors.white),
                ),
              ),
            ),
            const SizedBox(width: 10),
            _HoldButton(
              icon: Icons.keyboard_arrow_right_rounded,
              onDown: () => _holdStart('R'),
              onUp: _holdEnd,
            ),
          ],
        ),
        const SizedBox(height: 10),
        _HoldButton(
          icon: Icons.keyboard_arrow_down_rounded,
          onDown: () => _holdStart('B'),
          onUp: _holdEnd,
        ),
        const SizedBox(height: 6),
        Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            const Flexible(
              child: Text(
                'Hold a button to drive. The car stops when you let go.',
                style: TextStyle(color: kMuted, fontSize: 12),
              ),
            ),
            TextButton.icon(
              onPressed: _resetTrip,
              icon: const Icon(Icons.restart_alt_rounded, size: 18),
              label: const Text('Reset trip'),
            ),
          ],
        ),
      ],
    );
  }
}

// ------------------------------------------------------------------ widgets

class _Glass extends StatelessWidget {
  const _Glass({
    required this.child,
    this.radius = 28,
    this.padding = const EdgeInsets.all(18),
  });

  final Widget child;
  final double radius;
  final EdgeInsets padding;

  @override
  Widget build(BuildContext context) {
    return ClipRRect(
      borderRadius: BorderRadius.circular(radius),
      child: BackdropFilter(
        filter: ImageFilter.blur(sigmaX: 16, sigmaY: 16),
        child: Container(
          padding: padding,
          decoration: BoxDecoration(
            color: kPanel,
            borderRadius: BorderRadius.circular(radius),
            border: Border.all(color: const Color(0x1FFFFFFF)),
          ),
          child: child,
        ),
      ),
    );
  }
}

class _RoundButton extends StatelessWidget {
  const _RoundButton({
    required this.icon,
    required this.onTap,
    this.active = false,
  });

  final IconData icon;
  final VoidCallback onTap;
  final bool active;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: active ? kCar : kPanel,
      shape: const CircleBorder(side: BorderSide(color: Color(0x1FFFFFFF))),
      child: InkWell(
        customBorder: const CircleBorder(),
        onTap: onTap,
        child: SizedBox(
          width: 48,
          height: 48,
          child: Icon(icon, color: active ? kInk : kText),
        ),
      ),
    );
  }
}

class _CarMarker extends StatelessWidget {
  const _CarMarker({required this.heading});

  final double heading;

  @override
  Widget build(BuildContext context) {
    return Transform.rotate(
      angle: heading * pi / 180,
      child: Container(
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          color: kCar,
          border: Border.all(color: Colors.white, width: 3),
          boxShadow: [
            BoxShadow(
              color: kCar.withAlpha(140),
              blurRadius: 18,
              spreadRadius: 4,
            ),
          ],
        ),
        child: const Icon(Icons.navigation_rounded, color: kInk, size: 28),
      ),
    );
  }
}

class _HoldButton extends StatefulWidget {
  const _HoldButton({
    required this.icon,
    required this.onDown,
    required this.onUp,
  });

  final IconData icon;
  final VoidCallback onDown;
  final VoidCallback onUp;

  @override
  State<_HoldButton> createState() => _HoldButtonState();
}

class _HoldButtonState extends State<_HoldButton> {
  bool _down = false;

  void _set(bool v) {
    if (mounted) setState(() => _down = v);
  }

  @override
  Widget build(BuildContext context) {
    return Listener(
      onPointerDown: (_) {
        _set(true);
        widget.onDown();
      },
      onPointerUp: (_) {
        _set(false);
        widget.onUp();
      },
      onPointerCancel: (_) {
        _set(false);
        widget.onUp();
      },
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 90),
        width: 68,
        height: 68,
        decoration: BoxDecoration(
          color: _down ? kCar : kSurface,
          borderRadius: BorderRadius.circular(22),
        ),
        child: Icon(
          widget.icon,
          size: 38,
          color: _down ? kInk : kText,
        ),
      ),
    );
  }
}
