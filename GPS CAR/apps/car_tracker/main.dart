import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_compass/flutter_compass.dart';
import 'package:geolocator/geolocator.dart';
import 'package:http/http.dart' as http;
import 'package:wakelock_plus/wakelock_plus.dart';

import 'server_config.dart';

// ================== CHANGE THESE ==================
// The LAPTOP server: the same one the controller app uses. Its address lives in server_config.dart (one shared file).
// START looks for the laptop by itself on the Wi-Fi; you can also type the address on the screen.

// These two only change the direction number SHOWN on this screen.
// What is SENT is the raw magnetic compass: the laptop applies the declination and the mounting
// offset itself (dashboard -> Calibration), so the correction is made once, in one place.
const double magDeclination = 5.0;
const double compassOffset = 0.0;
// ==================================================

void main() => runApp(const CarTrackerApp());

class CarTrackerApp extends StatelessWidget {
  const CarTrackerApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Car Tracker',
      theme: ThemeData(colorSchemeSeed: Colors.indigo, useMaterial3: true),
      home: const TrackerPage(),
    );
  }
}

class TrackerPage extends StatefulWidget {
  const TrackerPage({super.key});

  @override
  State<TrackerPage> createState() => _TrackerPageState();
}

class _TrackerPageState extends State<TrackerPage> {
  StreamSubscription<Position>? _posSub;
  StreamSubscription<CompassEvent>? _compassSub;
  Timer? _timer;

  bool _running = false;
  bool _forceRawGps = true;
  String _status = 'Stopped';
  String _lastError = '';
  Position? _last;
  double? _compassMag; // raw magnetic compass, 0..360
  int _sent = 0;
  int _failed = 0;
  DateTime? _startedAt;
  DateTime? _lastPosAt; // when the newest GPS fix arrived
  bool _sending = false;
  DateTime _lastFb = DateTime.fromMillisecondsSinceEpoch(0);
  int _failStreak = 0;
  DateTime _lastDiscover = DateTime.fromMillisecondsSinceEpoch(0);
  final TextEditingController _serverCtl = TextEditingController(text: defaultServerAddress);

  // Compass heading corrected for mounting and declination (true north).
  double? get _heading {
    final c = _compassMag;
    if (c == null) return null;
    return (((c + compassOffset + magDeclination) % 360) + 360) % 360;
  }

  String _cardinal(double h) {
    const d = ['N', 'NE', 'E', 'SE', 'S', 'SW', 'W', 'NW'];
    final i = (((h + 22.5) % 360) ~/ 45);
    return d[i];
  }

  Future<bool> _ensurePermission() async {
    if (!await Geolocator.isLocationServiceEnabled()) {
      setState(() => _status = 'Turn ON Location (GPS) in phone settings');
      return false;
    }
    var perm = await Geolocator.checkPermission();
    if (perm == LocationPermission.denied) {
      perm = await Geolocator.requestPermission();
    }
    if (perm == LocationPermission.deniedForever) {
      setState(() => _status = 'Location blocked: allow it in app settings');
      await Geolocator.openAppSettings();
      return false;
    }
    if (perm == LocationPermission.denied) {
      setState(() => _status = 'Location permission denied');
      return false;
    }
    return true;
  }

  Future<void> _start() async {
    if (_serverCtl.text.trim().isEmpty) {
      setState(() => _status = 'Type the laptop address first (IP:5000)');
      return;
    }
    if (!await _ensurePermission()) return;

    if (!useFirebase) {
      setState(() => _status = 'Looking for the laptop...');
      final found = await discoverServer();
      if (found != null) _serverCtl.text = found; // otherwise the typed address is used
    }

    await WakelockPlus.enable(); // keep screen on so GPS keeps running
    _startedAt = DateTime.now();
    _lastError = '';
    _last = null;

    final settings = AndroidSettings(
      accuracy: LocationAccuracy.best,
      distanceFilter: 0,
      intervalDuration: const Duration(seconds: 1),
      forceLocationManager: _forceRawGps,
    );

    _posSub = Geolocator.getPositionStream(locationSettings: settings).listen(
          (p) {
        if (!mounted) return;
        _lastPosAt = DateTime.now();
        setState(() => _last = p);
      },
      onError: (e) {
        if (!mounted) return;
        setState(() => _lastError = 'GPS error: $e');
      },
    );

    final events = FlutterCompass.events;
    if (events == null) {
      _lastError = 'This phone has no compass sensor';
    } else {
      _compassSub = events.listen((e) {
        final h = e.heading;
        if (h != null) _compassMag = (h + 360) % 360;
      });
    }

    _timer = Timer.periodic(const Duration(milliseconds: 200), (_) => _tick());

    setState(() {
      _running = true;
      _status = 'Waiting for GPS fix...';
    });
  }

  Future<void> _stop() async {
    _timer?.cancel();
    await _posSub?.cancel();
    await _compassSub?.cancel();
    _timer = null;
    _posSub = null;
    _compassSub = null;
    await WakelockPlus.disable();
    if (!mounted) return;
    setState(() {
      _running = false;
      _status = 'Stopped';
    });
  }

  // Runs 5 times a second: sends the latest location + raw compass to the laptop (http://<laptop>/phone/sensors).
  // The compass is sent even before the first GPS fix, so the laptop can show it.
  Future<void> _tick() async {
    if (_sending) return;
    final p = _last;
    if (p == null && _compassMag == null) {
      final secs = DateTime.now().difference(_startedAt!).inSeconds;
      if (!mounted) return;
      setState(() {
        _status = secs > 30
            ? 'No GPS fix after ${secs}s - go outside, check Location settings'
            : 'Waiting for GPS fix... (${secs}s)';
      });
      return;
    }

    if (useFirebase) {
      // Same message as before, to the same place in YOUR Firebase: car/location. The laptop reads it from there.
      if (p == null) {
        if (mounted) setState(() => _status = 'Waiting for GPS fix...');
        return;
      }
      if (DateTime.now().difference(_lastFb).inMilliseconds < 500) return; // 2 per second is plenty
      _lastFb = DateTime.now();
      _sending = true;
      try {
        final res = await http
            .put(Uri.parse('$firebaseUrl/car/location.json'),
            body: jsonEncode({
              'lat': p.latitude,
              'lon': p.longitude,
              'accuracy': p.accuracy,
              'speed': p.speed,
              'gps_heading': p.heading, // direction of travel (only valid when moving)
              'compass_mag': _compassMag, // raw magnetic compass
              'heading': _heading, // corrected compass, true north  <- the laptop uses this
              'ts': DateTime.now().millisecondsSinceEpoch,
            }))
            .timeout(const Duration(seconds: 5));
        if (!mounted) return;
        setState(() {
          if (res.statusCode == 200) {
            _sent++;
            _status = 'Sending OK (Firebase)';
          } else {
            _failed++;
            _status = 'Server error ${res.statusCode}';
            _lastError = res.body;
          }
        });
      } catch (e) {
        if (!mounted) return;
        setState(() {
          _failed++;
          _status = 'Send failed (check internet)';
          _lastError = '$e';
        });
      } finally {
        _sending = false;
      }
      return;
    }

    final payload = <String, dynamic>{
      'heading': _compassMag, // raw magnetic compass (the laptop corrects it)
      'ts': DateTime.now().millisecondsSinceEpoch,
    };
    if (p != null) {
      payload.addAll({
        'lat': p.latitude,
        'lng': p.longitude,
        'acc': p.accuracy,
        'speed': p.speed,
        'pos_age_ms': DateTime.now().difference(_lastPosAt ?? DateTime.now()).inMilliseconds,
      });
    }

    _sending = true;
    try {
      final res = await http
          .post(Uri.http(_serverCtl.text.trim(), '/phone/sensors'),
          headers: {'Content-Type': 'application/json'}, body: jsonEncode(payload))
          .timeout(const Duration(seconds: 2));
      if (!mounted) return;
      if (res.statusCode == 200) {
        _failStreak = 0;
        setState(() {
          _sent++;
          _status = p == null ? 'Sending compass only, waiting for GPS...' : 'Sending OK';
        });
      } else {
        setState(() {
          _failed++;
          _status = 'Laptop error ${res.statusCode}';
          _lastError = res.body;
        });
      }
    } catch (e) {
      _failStreak++;
      if (_failStreak >= 10 && DateTime.now().difference(_lastDiscover).inSeconds >= 10) {
        _lastDiscover = DateTime.now(); // the laptop IP changed (new hotspot session)? look again
        discoverServer().then((a) {
          if (a != null && mounted) setState(() => _serverCtl.text = a);
        });
      }
      if (!mounted) return;
      setState(() {
        _failed++;
        _status = 'Send failed (same Wi-Fi as the laptop? address correct? server.py running?)';
        _lastError = '$e';
      });
    } finally {
      _sending = false;
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    _posSub?.cancel();
    _compassSub?.cancel();
    WakelockPlus.disable();
    _serverCtl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final p = _last;
    final h = _heading;
    return Scaffold(
      appBar: AppBar(title: const Text('Car Tracker')),
      body: Padding(
        padding: const EdgeInsets.all(20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(_status, style: Theme.of(context).textTheme.titleLarge),
            const SizedBox(height: 16),
            Text('Latitude:   ${p?.latitude.toStringAsFixed(6) ?? '-'}'),
            Text('Longitude:  ${p?.longitude.toStringAsFixed(6) ?? '-'}'),
            Text('Accuracy:   ${p?.accuracy.toStringAsFixed(1) ?? '-'} m'),
            Text('Speed:      ${p?.speed.toStringAsFixed(1) ?? '-'} m/s'),
            const SizedBox(height: 16),
            Text(
              h == null
                  ? 'Direction: -'
                  : 'Direction: ${h.toStringAsFixed(0)}\u00B0  ${_cardinal(h)}',
              style: Theme.of(context).textTheme.headlineSmall,
            ),
            Text(
              'Magnetic (raw): ${_compassMag?.toStringAsFixed(0) ?? '-'}\u00B0',
            ),
            const SizedBox(height: 16),
            Text('Sent: $_sent    Failed: $_failed'),
            if (_lastError.isNotEmpty) ...[
              const SizedBox(height: 8),
              Text(
                _lastError,
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
            ],
            const Spacer(),
            TextField(
              controller: _serverCtl,
              enabled: !_running && !useFirebase,
              keyboardType: TextInputType.url,
              decoration: const InputDecoration(
                labelText: useFirebase ? 'Sending through Firebase' : 'Laptop address (IP:5000)',
                border: OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 8),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('Use raw GPS (recommended)'),
              value: _forceRawGps,
              onChanged:
              _running ? null : (v) => setState(() => _forceRawGps = v),
            ),
            const SizedBox(height: 8),
            SizedBox(
              width: double.infinity,
              height: 56,
              child: FilledButton(
                onPressed: _running ? _stop : _start,
                child: Text(_running ? 'STOP' : 'START SENDING'),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
