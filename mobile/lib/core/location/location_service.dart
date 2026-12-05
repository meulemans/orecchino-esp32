// location_service.dart — the phone's position and compass heading.
//
// Failures are reported, not swallowed: [status] says why there is no
// position (permission denied, location services off, an error), and the
// screens say so instead of showing a range from nowhere. Pushing the
// position to a detector is the app controller's job, and only to a
// verified, pinned detector.
//
// How hard it works follows the power policy ([configure]): high accuracy
// with a 5 m filter on Live and Find, medium with 50 m (every 30 s at most
// on Android) elsewhere, none at all in Saver's background (the last fix
// stays). The compass runs only while a screen that turns with it is
// visible, and its heading has its own listenable ([heading]), published at
// most [compassHz] times a second and only for a turn of 2° or more (or any
// turn after a second), so turning the phone never rebuilds the whole app.
//
// Part of orecchino-esp32. SPDX-License-Identifier: GPL-3.0-or-later

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_compass/flutter_compass.dart';
import 'package:geolocator/geolocator.dart';

import '../power/power_policy.dart';

class PhoneLocation {
  final double lat;
  final double lon;
  final double? altitudeM; // only when the platform gives a valid altitude
  final double? accuracyM;
  final int timeMs;

  const PhoneLocation({
    required this.lat,
    required this.lon,
    this.altitudeM,
    this.accuracyM,
    required this.timeMs,
  });
}

enum LocationStatus { starting, ok, denied, deniedForever, servicesOff, error }

class LocationService extends ChangeNotifier {
  static const _fixLimit = Duration(seconds: 10);
  static const _fixMaxAge = Duration(minutes: 1);
  static const _clockTolerance = Duration(seconds: 5);
  static const _recoveryDelay = Duration(seconds: 1);
  static const _streamStoppedMessage = 'position updates stopped. Reopen the app to restart them.';

  final int Function() _clock;
  PhoneLocation? _current;
  final ValueNotifier<double?> _heading = ValueNotifier<double?>(null);
  bool _started = false; // start() ran for real (the fakes in tests skip it)
  bool _allowed = false;
  bool _requestedPermission = false;
  Future<void>? _checking;
  int _availabilityRevision = 0;
  int _positionRevision = 0;
  Future<void>? _positionCancellation;
  Future<void>? _fixInFlight;
  Timer? _streamRecovery;
  bool _streamStopped = false;
  bool _forceLocationManager = false;
  LocationPrecision _precision = LocationPrecision.high;
  int _compassHz = 10;
  int _headingMs = 0;
  double? _rawHeading;
  LocationStatus _status = LocationStatus.starting;
  String? _error;
  StreamSubscription<Position>? _posSub;
  StreamSubscription<CompassEvent>? _compassSub;
  StreamSubscription<ServiceStatus>? _svcSub;
  bool _disposed = false;

  LocationService({int Function()? clock}) : _clock = clock ?? _nowMs;

  static int _nowMs() => DateTime.now().millisecondsSinceEpoch;

  PhoneLocation? get currentLocation => _current;

  /// Compass heading, degrees true-ish (magnetic where the platform gives
  /// no true heading); null when the phone has no compass or no reading.
  double? get headingDeg => _heading.value;

  /// The heading, throttled (see the file comment); only the views that
  /// turn with the phone listen to it.
  ValueListenable<double?> get heading => _heading;

  LocationPrecision get precision => _precision;
  int get compassHz => _compassHz;
  bool get compassRunning => _compassSub != null;

  /// Apply the power policy: position precision, and the compass rate
  /// (0 = off).
  void configure({required LocationPrecision precision, required int compassHz}) {
    final precisionChanged = _precision != precision;
    _precision = precision;
    _compassHz = compassHz;
    if (!_started || _disposed) return;
    if (compassHz > 0) {
      _startCompass();
    } else {
      _stopCompass();
    }
    if (_allowed && precisionChanged) unawaited(_restartPosition());
  }
  LocationStatus get status => _status;
  String? get error => _error;

  /// Words for the screens, or null when the position is fine.
  String? get problem => switch (_status) {
        LocationStatus.ok => null,
        LocationStatus.starting => 'Finding your position',
        LocationStatus.denied => 'Location permission denied: no range or bearing',
        LocationStatus.deniedForever => 'Location permission denied in Settings: no range or bearing',
        LocationStatus.servicesOff => 'Location services are off: no range or bearing',
        LocationStatus.error => '${_current == null ? 'No position' : 'Location'}: ${_error ?? 'unknown error'}',
      };

  void _set(LocationStatus s, [String? err]) {
    if (_disposed) return;
    _status = s;
    _error = err;
    notifyListeners();
  }

  Future<void> start() async {
    if (_disposed) return;
    if (_started) {
      await _checking;
      return;
    }
    _started = true;
    if (_compassHz > 0) _startCompass();
    try {
      _svcSub = Geolocator.getServiceStatusStream().listen(_onServiceStatus,
          onError: (Object e) => debugPrint('location service status: $e'));
    } catch (e) {
      debugPrint('location service status unavailable: $e');
    }
    await resume();
  }

  /// Recheck the Settings switches and renew the native stream on foregrounding.
  Future<void> resume() async {
    if (!_started || _disposed) return;
    await (_checking ??= _checkAvailability().whenComplete(() => _checking = null));
  }

  void _onServiceStatus(ServiceStatus status) {
    if (_disposed) return;
    if (status == ServiceStatus.disabled) {
      _availabilityRevision++;
      _block(LocationStatus.servicesOff);
    } else if (_status == LocationStatus.servicesOff) {
      unawaited(_resumeAfterCheck());
    }
  }

  Future<void> _resumeAfterCheck() async {
    await _checking;
    if (_status == LocationStatus.servicesOff) await resume();
  }

  Future<void> _checkAvailability() async {
    final revision = _availabilityRevision;
    bool valid() => !_disposed && revision == _availabilityRevision;
    try {
      final enabled = await Geolocator.isLocationServiceEnabled();
      if (!valid()) return;
      if (!enabled) {
        _block(LocationStatus.servicesOff);
        return;
      }
      var perm = await Geolocator.checkPermission();
      if (!valid()) return;
      if (perm == LocationPermission.denied && !_requestedPermission) {
        perm = await Geolocator.requestPermission();
        _requestedPermission = true;
      }
      if (!valid()) return;
      if (perm == LocationPermission.denied) {
        _block(LocationStatus.denied);
        return;
      }
      if (perm == LocationPermission.deniedForever) {
        _block(LocationStatus.deniedForever);
        return;
      }
      _allowed = true;
      await _restartPosition(refresh: true);
    } catch (e) {
      if (valid()) _set(LocationStatus.error, e.toString());
    }
  }

  static LocationSettings settingsFor(LocationPrecision p, {bool forceLocationManager = false}) {
    final high = p == LocationPrecision.high;
    final accuracy = high ? LocationAccuracy.high : LocationAccuracy.medium;
    final distance = high ? 5 : 50;
    if (defaultTargetPlatform == TargetPlatform.android) {
      return AndroidSettings(
        accuracy: accuracy,
        distanceFilter: distance,
        intervalDuration: high ? null : const Duration(seconds: 30),
        forceLocationManager: forceLocationManager,
      );
    }
    if (defaultTargetPlatform == TargetPlatform.iOS) {
      return AppleSettings(accuracy: accuracy, distanceFilter: distance, allowBackgroundLocationUpdates: false);
    }
    return LocationSettings(accuracy: accuracy, distanceFilter: distance);
  }

  void _block(LocationStatus status) {
    _allowed = false;
    _stopPosition();
    _current = null;
    _set(status);
  }

  Future<void>? _stopPosition() {
    _positionRevision++;
    _streamRecovery?.cancel();
    _streamRecovery = null;
    _streamStopped = false;
    if (_posSub != null) {
      // The native plugins cache the Dart stream until cancellation. Starting
      // the replacement first may reuse the inactive stream and its settings.
      _positionCancellation = _posSub!.cancel().catchError((Object e) {
        debugPrint('cancel location stream: $e');
      });
      _posSub = null;
    }
    return _positionCancellation;
  }

  Future<void> _restartPosition({bool refresh = false, bool mayRecover = true, bool checkFix = true}) async {
    if (_disposed || !_allowed) return;
    final cancellation = _stopPosition();
    final revision = _positionRevision;
    if (cancellation != null) await cancellation;
    if (!_positionActive(revision)) return;

    final previous = _current;
    if (previous != null && !_recent(previous.timeMs)) _current = null;
    if (_current == null && (previous != null || _status != LocationStatus.starting)) {
      _set(LocationStatus.starting);
    }
    if (!_positionActive(revision)) return;
    final previousTime = _current?.timeMs;
    var canRecover = mayRecover;
    try {
      _posSub = Geolocator.getPositionStream(
        locationSettings: settingsFor(_precision, forceLocationManager: _forceLocationManager),
      ).listen((position) {
        if (_positionActive(revision) && _onPosition(position, fromStream: true) && _positionActive(revision)) {
          canRecover = true;
          _streamRecovery?.cancel();
          _streamRecovery = null;
        }
      }, onError: (Object e) => _onStreamError(revision, canRecover, e), onDone: () {
        _onStreamError(revision, canRecover, StateError('position updates stopped'));
      });
    } catch (e) {
      _onStreamError(revision, mayRecover, e);
    }
    if (checkFix && (refresh || previousTime == null)) {
      unawaited(_refreshPosition(revision, previousTime));
    }
  }

  void _onStreamError(int revision, bool mayRecover, Object e) {
    if (!_positionActive(revision)) return;
    if (e is PermissionDeniedException) {
      _block(LocationStatus.denied);
      return;
    }
    if (e is LocationServiceDisabledException && defaultTargetPlatform != TargetPlatform.android) {
      _block(LocationStatus.servicesOff);
      return;
    }
    debugPrint('location stream: $e');
    if (mayRecover) {
      _streamRecovery ??= Timer(_recoveryDelay, () {
        if (_positionActive(revision)) unawaited(_restartPosition(refresh: true, mayRecover: false));
      });
    } else {
      _streamStopped = true;
      if (_current != null) _set(LocationStatus.error, _streamStoppedMessage);
    }
  }

  bool _positionActive(int revision) => !_disposed && _allowed &&
      _precision != LocationPrecision.off && _positionRevision == revision;

  Future<void> _refreshPosition(int revision, int? previousTime) async {
    // On iOS there is one native one-shot callback. Keep a previous request
    // from replacing the callback of a new one after a rapid policy change.
    final pending = _fixInFlight;
    if (pending != null) await pending;
    if (!_positionActive(revision) || _current?.timeMs != previousTime) return;
    await (_fixInFlight = _requestFix(revision, previousTime).whenComplete(() => _fixInFlight = null));
  }

  Future<void> _requestFix(int revision, int? previousTime) async {
    final android = defaultTargetPlatform == TargetPlatform.android;
    var useLocationManager = _forceLocationManager;
    final accuracy = _precision == LocationPrecision.high ? LocationAccuracy.high : LocationAccuracy.medium;
    bool needsFix() => _positionActive(revision) && _current?.timeMs == previousTime;
    while (needsFix()) {
      try {
        final settings = switch (defaultTargetPlatform) {
          TargetPlatform.android =>
            AndroidSettings(accuracy: accuracy, forceLocationManager: useLocationManager, timeLimit: _fixLimit),
          TargetPlatform.iOS =>
            AppleSettings(accuracy: accuracy, timeLimit: _fixLimit, allowBackgroundLocationUpdates: false),
          _ => LocationSettings(accuracy: accuracy, timeLimit: _fixLimit),
        };
        final position = await Geolocator.getCurrentPosition(locationSettings: settings).timeout(_fixLimit);
        if (!needsFix()) return;
        if (!_onPosition(position)) throw StateError('the provider returned an old or invalid fix');
        if (android && _positionActive(revision)) {
          // A valid one-shot with no newer stream fix may mean the first
          // listener attached before the Android location service was bound.
          _forceLocationManager = useLocationManager;
          unawaited(_restartPosition(checkFix: false, mayRecover: false));
        }
        return;
      } on PermissionDeniedException {
        if (needsFix()) _block(LocationStatus.denied);
        return;
      } catch (e) {
        if (!needsFix()) return;
        debugPrint('current position: $e');
        if (android && !useLocationManager) {
          useLocationManager = true;
          continue;
        }
        if (e is LocationServiceDisabledException) {
          _block(LocationStatus.servicesOff);
        } else if (_current == null || !_recent(_current!.timeMs)) {
          _current = null;
          _set(LocationStatus.error, 'the phone has not provided a location fix. '
              'Try outdoors or reopen the app after checking Location settings.');
        }
        return;
      }
    }
  }

  bool _recent(int timeMs) {
    final age = _clock() - timeMs;
    return age <= _fixMaxAge.inMilliseconds && age >= -_clockTolerance.inMilliseconds;
  }

  bool _onPosition(Position pos, {bool fromStream = false}) {
    final timeMs = pos.timestamp.millisecondsSinceEpoch;
    final previous = _current;
    if (!pos.latitude.isFinite || pos.latitude.abs() > 90 ||
        !pos.longitude.isFinite || pos.longitude.abs() > 180 ||
        !_recent(timeMs) || (previous != null && timeMs <= previous.timeMs &&
            previous.timeMs <= _clock() + _clockTolerance.inMilliseconds)) {
      return false;
    }
    _current = PhoneLocation(
      lat: pos.latitude,
      lon: pos.longitude,
      altitudeM: pos.altitudeAccuracy > 0 && pos.altitude.isFinite ? pos.altitude : null,
      accuracyM: pos.accuracy.isFinite && pos.accuracy >= 0 ? pos.accuracy : null,
      timeMs: timeMs,
    );
    if (fromStream) _streamStopped = false;
    if (_streamStopped) {
      _set(LocationStatus.error, _streamStoppedMessage);
    } else {
      _set(LocationStatus.ok);
    }
    return true;
  }

  void _startCompass() {
    if (_compassSub != null) return;
    final events = FlutterCompass.events;
    if (events == null) return; // no magnetometer
    _compassSub = events.listen((event) {
      final h = event.heading;
      if (h == null || _disposed) return;
      onCompass((h + 360) % 360, DateTime.now().millisecondsSinceEpoch);
    }, onError: (Object e) => debugPrint('compass: $e'));
  }

  void _stopCompass() {
    _compassSub?.cancel();
    _compassSub = null;
  }

  /// A compass reading: published at most [compassHz] a second, and only
  /// for a turn of 2° or more (any turn after a second).
  @visibleForTesting
  void onCompass(double deg, int nowMs) {
    _rawHeading = deg;
    final last = _heading.value;
    final hz = _compassHz <= 0 ? 10 : _compassHz;
    final since = nowMs - _headingMs;
    if (last != null) {
      if (since < 1000 ~/ hz) return;
      final turn = ((deg - last + 540) % 360 - 180).abs();
      if (turn < 2 && !(turn >= 0.5 && since >= 1000)) return;
    }
    _headingMs = nowMs;
    _heading.value = deg;
  }

  /// The last raw compass reading (unthrottled), for tests.
  @visibleForTesting
  double? get rawHeading => _rawHeading;

  @override
  void dispose() {
    _disposed = true;
    _stopPosition();
    _compassSub?.cancel();
    _svcSub?.cancel();
    _heading.dispose();
    super.dispose();
  }
}
