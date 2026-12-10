import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'cloud_sync_test.dart' as sync;
import 'login_test.dart' as login;

import 'package:ruta_esp32/models/gps_position.dart';
import 'package:ruta_esp32/ui/tracker_chat.dart';

void main() {
  final now = DateTime.utc(2026, 12, 8, 12, 30);
  GpsPosition reading(
    DateTime time, {
    int id = 1,
    double latitude = 10.125,
    double? battery = 0,
    double speed = 12,
  }) => GpsPosition(
    id: id,
    latitude: latitude,
    longitude: -120.375,
    recordedAt: time,
    speedKmh: speed,
    batteryPercent: battery,
  );
  test('Battery distinguishes zero from missing; no coordinates in reply', () {
    expect(trackerAnswer('Batería', [reading(now)], now: now), contains('0 %'));
    expect(
      trackerAnswer('Batería', [reading(now, battery: null)], now: now),
      contains('No se recibió'),
    );
    expect(
      trackerAnswer('¿Dónde está?', [reading(now)], now: now),
      contains('Mapa'),
    );
    expect(
      trackerAnswer('¿Dónde está?', [reading(now)], now: now),
      isNot(contains('10.125')),
    );
  });
  test('Freshness and route gaps do not imply live connectivity or pauses', () {
    final earlier = reading(
      now.subtract(const Duration(hours: 2)),
      latitude: 50,
    );
    final recent = reading(now, id: 2);
    expect(
      trackerAnswer('¿Está activo?', [earlier], now: now),
      contains('no confirma'),
    );
    expect(
      trackerAnswer('¿Está activo?', [recent], now: now),
      contains('no confirma'),
    );
    expect(
      trackerAnswer('Resume el recorrido', [earlier, recent], now: now),
      contains('0,00 km'),
    );
    expect(
      trackerAnswer('Resume el recorrido', [earlier, recent], now: now),
      contains('1 huecos'),
    );
  });
  test('Routine needs observations on at least three separate days', () {
    final points = <GpsPosition>[];
    for (var day = 5; day <= 7; day++) {
      points.add(reading(DateTime.utc(2026, 12, day, 12, 31), id: day * 2));
      points.add(
        reading(
          DateTime.utc(2026, 12, day, 12, 32),
          id: day * 2 + 1,
          latitude: 10.127,
        ),
      );
    }
    expect(
      trackerAnswer(
        '¿Qué horarios se repiten?',
        points.take(4).toList(),
        now: now,
      ),
      contains('No hay suficientes'),
    );
    expect(
      trackerAnswer('¿Qué horarios se repiten?', points, now: now),
      contains('3 días'),
    );
    expect(
      trackerAnswer('Noticias de hoy', points, now: now),
      contains('Solo puedo ayudarte'),
    );
  });

  testWidgets(
    'Chat discards demo and cloud transcript on session transitions',
    (tester) async {
      final c = login.controller(
        sync.Memory(),
        MockClient((request) async {
          if (request.url.path.endsWith('/login')) return login.loggedIn();
          if (request.url.path.endsWith('/logout')) {
            return http.Response('', 204);
          }
          return sync.response([
            {...sync.point(1), 'battery_percent': 27},
          ], 1);
        }),
      );
      addTearDown(c.dispose);
      await c.initialize();
      await c.enterDemo();
      await tester.pumpWidget(MaterialApp(home: TrackerChat(tracker: c)));
      await tester.tap(find.widgetWithText(ActionChip, 'Batería'));
      await tester.pumpAndSettle();
      expect(find.textContaining('Datos de ejemplo.'), findsOneWidget);
      await c.signIn('prototipo', 'test-only');
      await tester.pumpAndSettle();
      expect(find.text('Tú'), findsNothing);
      expect(find.textContaining('Datos de ejemplo.'), findsNothing);
      await tester.tap(find.widgetWithText(ActionChip, 'Batería'));
      await tester.pumpAndSettle();
      expect(find.textContaining('Batería: 27 %'), findsOneWidget);
      await c.signOut();
      await tester.pumpAndSettle();
      expect(find.textContaining('27 %'), findsNothing);
      await tester.tap(find.widgetWithText(ActionChip, 'Batería'));
      await tester.pumpAndSettle();
      expect(find.text('Tú'), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );
}
