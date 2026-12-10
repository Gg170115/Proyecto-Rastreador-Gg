import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:geolocator/geolocator.dart';

enum TrackingState {
  idle,
  starting,
  waiting,
  live,
  denied,
  blocked,
  disabled,
  error,
}

abstract interface class LocationAccess {
  Future<bool> serviceEnabled();
  Future<LocationPermission> checkPermission();
  Future<LocationPermission> requestPermission();
  Stream<Position> positions();
  Stream<ServiceStatus> serviceChanges();
}

class PhoneLocation implements LocationAccess {
  const PhoneLocation();

  @override
  Future<bool> serviceEnabled() => Geolocator.isLocationServiceEnabled();
  @override
  Future<LocationPermission> checkPermission() => Geolocator.checkPermission();
  @override
  Future<LocationPermission> requestPermission() =>
      Geolocator.requestPermission();
  @override
  Stream<ServiceStatus> serviceChanges() => Geolocator.getServiceStatusStream();
  @override
  Stream<Position> positions() {
    final settings = defaultTargetPlatform == TargetPlatform.android
        ? AndroidSettings(
            // Use the native location provider, including emulator GNSS fixes.
            forceLocationManager: true,
            accuracy: LocationAccuracy.high,
            distanceFilter: 0,
            intervalDuration: const Duration(seconds: 1),
          )
        : const LocationSettings(accuracy: LocationAccuracy.high);
    return Geolocator.getPositionStream(locationSettings: settings);
  }
}

class LocationController extends ChangeNotifier {
  LocationController([this._access = const PhoneLocation()]);

  final LocationAccess _access;
  StreamSubscription<Position>? _positions;
  StreamSubscription<ServiceStatus>? _services;
  int _attempt = 0;
  bool _disposed = false;
  TrackingState _state = TrackingState.idle;
  Position? _position;

  TrackingState get state => _state;
  Position? get position => _position;
  bool get tracking =>
      _state == TrackingState.waiting || _state == TrackingState.live;

  bool _isCurrent(int attempt) => !_disposed && attempt == _attempt;

  void _show(TrackingState state, [Position? position]) {
    if (_disposed) return;
    _state = state;
    _position = position;
    notifyListeners();
  }

  Future<void> start() async {
    if (_disposed || tracking || _state == TrackingState.starting) return;
    final attempt = ++_attempt;
    _show(TrackingState.starting);
    try {
      final enabled = await _access.serviceEnabled();
      if (!_isCurrent(attempt)) return;
      if (!enabled) {
        _show(TrackingState.disabled);
        return;
      }

      var permission = await _access.checkPermission();
      if (!_isCurrent(attempt)) return;
      if (permission == LocationPermission.denied) {
        permission = await _access.requestPermission();
        if (!_isCurrent(attempt)) return;
      }
      if (permission == LocationPermission.deniedForever) {
        _show(TrackingState.blocked);
        return;
      }
      if (permission != LocationPermission.whileInUse &&
          permission != LocationPermission.always) {
        _show(TrackingState.denied);
        return;
      }

      _show(TrackingState.waiting);
      _positions = _access.positions().listen(
        (position) {
          if (_isCurrent(attempt)) _show(TrackingState.live, position);
        },
        onError: (Object error) => _failure(attempt, error),
        onDone: () => _failure(attempt, StateError('Location stream closed')),
      );
      _services = _access.serviceChanges().listen(
        (status) {
          if (status == ServiceStatus.disabled && _isCurrent(attempt)) {
            stop(TrackingState.disabled);
          }
        },
        // Position stream remains responsible for reporting provider errors.
        onError: (Object _) {},
      );
    } catch (error) {
      _failure(attempt, error);
    }
  }

  void _failure(int attempt, Object error) {
    if (!_isCurrent(attempt)) return;
    stop(switch (error) {
      LocationServiceDisabledException() => TrackingState.disabled,
      PermissionDeniedException() => TrackingState.denied,
      _ => TrackingState.error,
    });
  }

  void stop([TrackingState next = TrackingState.idle]) {
    ++_attempt;
    unawaited(_positions?.cancel());
    unawaited(_services?.cancel());
    _positions = null;
    _services = null;
    _show(next);
  }

  @override
  void dispose() {
    _disposed = true;
    stop();
    super.dispose();
  }
}
