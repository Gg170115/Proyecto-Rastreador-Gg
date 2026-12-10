import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:ruta_esp32/data/tracker_controller.dart';
import 'package:ruta_esp32/models/app_settings.dart';

const epoch = '0123456789abcdef0123456789abcdef';
Map<String, dynamic> point(int id, {int minute = 0, double speed = 0}) => {
  'id': id,
  'latitude': 0,
  'longitude': 0,
  'recorded_at': DateTime.utc(2026, 10, 22, 12, minute).toIso8601String(),
  'speed_kmh': speed,
};
http.Response response(
  List<Map<String, dynamic>> points,
  int cursor, {
  bool delta = false,
  bool more = false,
  String cutoff = '2026-09-22T00:00:00Z',
}) => http.Response(
  jsonEncode({
    'device_id': 'esp32-001',
    'positions': points,
    'sync': {
      'epoch': epoch,
      'cursor': cursor,
      'mode': delta ? 'delta' : 'snapshot',
      'has_more': more,
      'retained_since': cutoff,
    },
  }),
  200,
);

void main() {
  test(
    'merges late arrivals and corrections; empty delta preserves data',
    () async {
      var calls = 0;
      final controller = TrackerController(
        enablePolling: false,
        storage: Memory(),
        client: MockClient((r) async {
          expect(r.followRedirects, isFalse);
          switch (calls++) {
            case 0:
              expect(r.url.queryParameters.containsKey('cursor'), isFalse);
              return response([point(1, minute: 1)], 1);
            case 1:
              expect(r.url.queryParameters['cursor'], '1');
              expect(r.url.queryParameters['epoch'], epoch);
              return response(
                [point(2), point(1, minute: 1, speed: 10)],
                3,
                delta: true,
              );
            default:
              expect(r.url.queryParameters['cursor'], '3');
              return response([], 3, delta: true);
          }
        }),
      );
      addTearDown(controller.dispose);
      await controller.initialize();
      await controller.refresh();
      expect(controller.positions.map((p) => p.id), [2, 1]);
      expect(controller.latest!.speedKmh, 10);
      await controller.refresh();
      expect(controller.positions.length, 2);
      expect(controller.error, isNull);
    },
  );

  test('epoch reset reloads once, then follows new cursor', () async {
    var calls = 0;
    final controller = TrackerController(
      enablePolling: false,
      storage: Memory(),
      client: MockClient((r) async {
        switch (calls++) {
          case 0:
            return response([point(1)], 5);
          case 1:
            expect(r.url.queryParameters['cursor'], '5');
            return http.Response('{"code":"sync_reset"}', 409);
          default:
            expect(r.url.queryParameters.containsKey('cursor'), isFalse);
            return response([point(2)], 1);
        }
      }),
    );
    addTearDown(controller.dispose);
    await controller.initialize();
    await controller.refresh();
    expect(calls, 3);
    expect(controller.positions.single.id, 2);
    expect(controller.error, isNull);
  });

  test('changed source or token never reuses previous cursor', () async {
    final requests = <http.Request>[];
    final controller = TrackerController(
      enablePolling: false,
      storage: Memory(),
      client: MockClient((r) async {
        requests.add(r);
        return response(
          [point(1)],
          1,
          delta: r.url.queryParameters.containsKey('cursor'),
        );
      }),
    );
    addTearDown(controller.dispose);
    await controller.initialize();
    await controller.refresh();
    await controller.updateSettings(
      controller.settings,
      token: 'other-test-token',
    );
    await controller.updateSettings(
      controller.settings.copyWith(apiUrl: 'https://new.example.com'),
    );
    expect(requests.map((r) => r.url.queryParameters.containsKey('cursor')), [
      false,
      true,
      false,
      false,
    ]);
  });

  test('bad cursor does not advance; pagination drains and retention removes old points', () async {
    var calls = 0;
    final controller = TrackerController(
      enablePolling: false,
      storage: Memory(),
      client: MockClient((r) async {
        switch (calls++) {
          case 0:
            return response([point(1)], 5);
          case 1:
            return response([point(2)], 4, delta: true);
          case 2:
            expect(r.url.queryParameters['cursor'], '5');
            return response([point(2, minute: 1)], 6, delta: true, more: true);
          default:
            expect(r.url.queryParameters['cursor'], '6');
            return response(
              [point(3, minute: 2)],
              7,
              delta: true,
              cutoff: '2026-10-22T12:01:00Z',
            );
        }
      }),
    );
    addTearDown(controller.dispose);
    await controller.initialize();
    await controller.refresh();
    expect(controller.error, isNotNull);
    expect(controller.positions.single.id, 1);
    await controller.refresh();
    expect(calls, 4);
    expect(controller.positions.map((p) => p.id), [2, 3]);
    expect(controller.error, isNull);
  });

  test('empty cloud snapshot is valid and subsequent data appears', () async {
    var calls = 0;
    final controller = TrackerController(
      enablePolling: false,
      storage: Memory(),
      client: MockClient(
        (r) async => calls++ == 0
            ? response([], 0)
            : response([point(1)], 1, delta: true),
      ),
    );
    addTearDown(controller.dispose);
    await controller.initialize();
    expect(controller.positions, isEmpty);
    expect(controller.error, isNull);
    await controller.refresh();
    expect(controller.positions.single.id, 1);
  });
}

class Memory implements TrackerStorage {
  String? settings = jsonEncode(
    const AppSettings(
      apiUrl: 'https://gps.example.com',
      demoMode: false,
    ).toJson(),
  );
  String? token = 'test-read-token';
  @override
  Future<String?> readSettings() async => settings;
  @override
  Future<void> writeSettings(String value) async {
    settings = value;
  }

  @override
  Future<String?> readToken() async => token;
  @override
  Future<void> writeToken(String value) async {
    token = value;
  }

  @override
  Future<String?> readCache(String source) async => null;
  @override
  Future<void> writeCache(String source, String value) async {}
  @override
  Future<void> deleteCache(String source) async {}
}
