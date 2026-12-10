import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:geolocator/geolocator.dart';
import 'package:gps_demo/location_controller.dart';

class FakeLocation implements LocationAccess {
  bool enabled = true;
  LocationPermission before = LocationPermission.denied;
  LocationPermission after = LocationPermission.whileInUse;
  int requests = 0;
  final fixes = StreamController<Position>.broadcast();
  final service = StreamController<ServiceStatus>.broadcast();

  @override
  Future<bool> serviceEnabled() async => enabled;
  @override
  Future<LocationPermission> checkPermission() async => before;
  @override
  Future<LocationPermission> requestPermission() async {
    requests++;
    return after;
  }

  @override
  Stream<Position> positions() => fixes.stream;
  @override
  Stream<ServiceStatus> serviceChanges() => service.stream;
}

Position fix(double lat) => Position(
  latitude: lat,
  longitude: -99.13,
  timestamp: DateTime.utc(2026, 1, 1),
  accuracy: 5,
  altitude: 0,
  altitudeAccuracy: 0,
  heading: 0,
  headingAccuracy: 0,
  speed: 0,
  speedAccuracy: 0,
);

void main() {
  late FakeLocation fake;
  late LocationController tracker;

  setUp(() {
    fake = FakeLocation();
    tracker = LocationController(fake);
  });
  tearDown(() async {
    tracker.dispose();
    await fake.fixes.close();
    await fake.service.close();
  });

  test('detecta servicio desactivado antes de pedir permiso', () async {
    fake.enabled = false;
    await tracker.start();
    expect(tracker.state, TrackingState.disabled);
    expect(fake.requests, 0);
  });

  test('rechazo permite un nuevo intento y no inicia lectura', () async {
    fake.after = LocationPermission.denied;
    await tracker.start();
    expect(tracker.state, TrackingState.denied);
    expect(fake.fixes.hasListener, false);
    fake.after = LocationPermission.whileInUse;
    await tracker.start();
    expect(tracker.state, TrackingState.waiting);
    expect(fake.requests, 2);
  });

  test('distingue permiso bloqueado y no se suscribe', () async {
    fake.after = LocationPermission.deniedForever;
    await tracker.start();
    expect(tracker.state, TrackingState.blocked);
    expect(fake.fixes.hasListener, false);
  });

  test('actualiza coordenadas y no conserva la lectura al detener', () async {
    await tracker.start();
    expect(tracker.state, TrackingState.waiting);
    fake.fixes.add(fix(19.43));
    await pumpEventQueue();
    expect(tracker.state, TrackingState.live);
    expect(tracker.position?.latitude, 19.43);
    fake.fixes.add(fix(19.45));
    await pumpEventQueue();
    expect(tracker.position?.latitude, 19.45);
    tracker.stop();
    fake.fixes.add(fix(19.46));
    await pumpEventQueue();
    expect(tracker.state, TrackingState.idle);
    expect(tracker.position, isNull);
  });

  test('si el servicio se apaga durante el flujo lo cancela', () async {
    await tracker.start();
    fake.fixes.add(fix(19.43));
    await pumpEventQueue();
    fake.service.add(ServiceStatus.disabled);
    await pumpEventQueue();
    expect(tracker.state, TrackingState.disabled);
    expect(tracker.position, isNull);
    expect(fake.fixes.hasListener, false);
  });

  test('un error del proveedor muestra estado recuperable', () async {
    await tracker.start();
    fake.fixes.addError(StateError('sin proveedor'));
    await pumpEventQueue();
    expect(tracker.state, TrackingState.error);
    expect(fake.fixes.hasListener, false);
  });
}
