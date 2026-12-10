import 'package:flutter_test/flutter_test.dart';
import 'package:ruta_esp32/journey/journey_analysis.dart';
import 'package:ruta_esp32/models/gps_position.dart';

void main() {
  final start = DateTime.utc(2026, 10, 16, 12);

  JourneyPlan plan({
    List<RoutePoint> reference = const [RoutePoint(0, 0), RoutePoint(0, 0.02)],
    int stopMinutes = 5,
    int silenceMinutes = 3,
  }) => JourneyPlan(
    name: 'Camino a casa',
    reference: reference,
    createdAt: start,
    stopMinutes: stopMinutes,
    silenceMinutes: silenceMinutes,
  );

  GpsPosition fix(
    int seconds, {
    double latitude = 0,
    double longitude = 0.01,
    double speed = 10,
    int? id,
  }) => GpsPosition(
    id: id ?? seconds.abs(),
    latitude: latitude,
    longitude: longitude,
    speedKmh: speed,
    recordedAt: start.add(Duration(seconds: seconds)),
  );

  JourneyReport report(
    List<GpsPosition> positions, {
    int nowSeconds = 120,
    JourneyPlan? route,
  }) => analyzeJourney(
    plan: route ?? plan(),
    positions: positions,
    now: start.add(Duration(seconds: nowSeconds)),
    startedAt: start,
  );

  test('La distancia usa el segmento y el progreso usa su proyección', () {
    final result = report([fix(30)]);
    expect(result.status, JourneyStatus.following);
    expect(result.distanceFromRouteMeters, closeTo(0, 0.01));
    expect(result.progressPercent, closeTo(50, 0.01));
    expect(result.events, isEmpty);
  });

  test('Un punto fuera requiere otra lectura consecutiva para confirmar', () {
    final result = report([fix(30), fix(60, latitude: 0.003)]);
    expect(result.status, JourneyStatus.following);
    expect(result.detail, contains('por confirmar'));
    expect(result.events, isEmpty);
  });

  test(
    'Dos lecturas fuera confirman desvío, aunque estén junto al segmento',
    () {
      final result = report([
        fix(30, latitude: 0.003, longitude: 0.009),
        fix(60, latitude: 0.003, longitude: 0.011),
      ]);
      expect(result.status, JourneyStatus.deviated);
      expect(result.distanceFromRouteMeters, closeTo(333.6, 1));
      expect(result.events.single.kind, JourneyEventKind.deviation);
      expect(
        result.events.single.occurredAt,
        start.add(const Duration(minutes: 1)),
      );
    },
  );

  test(
    'Una vuelta al corredor corta la confirmación y registra recuperación',
    () {
      final result = report([
        fix(20, latitude: 0.003),
        fix(30, latitude: 0.003),
        fix(40),
        fix(60, latitude: 0.003),
      ]);
      expect(result.status, JourneyStatus.following);
      expect(result.detail, contains('por confirmar'));
      expect(result.events.map((event) => event.kind), [
        JourneyEventKind.deviation,
        JourneyEventKind.resumed,
      ]);
    },
  );

  test('Una ubicación antigua tiene prioridad sobre desvíos', () {
    final result = report([
      fix(10, latitude: 0.003),
      fix(20, latitude: 0.003),
    ], nowSeconds: 201);
    expect(result.status, JourneyStatus.noSignal);
    expect(result.events.last.kind, JourneyEventKind.signalGap);
    expect(result.latest?.recordedAt, start.add(const Duration(seconds: 20)));
  });

  test(
    'Sin datos espera y después pasa a sin señal desde el inicio de sesión',
    () {
      expect(report([]).status, JourneyStatus.waiting);
      final silent = report([], nowSeconds: 181);
      expect(silent.status, JourneyStatus.noSignal);
      expect(silent.latest, isNull);
      expect(silent.progressPercent, isNull);
      expect(
        silent.events.single.occurredAt,
        start.add(const Duration(minutes: 3)),
      );
    },
  );

  test('Lecturas anteriores al inicio no disparan avisos', () {
    final result = report([
      fix(-200, latitude: 0.003),
      fix(-100, latitude: 0.003),
    ]);
    expect(result.status, JourneyStatus.waiting);
    expect(result.events, isEmpty);
  });

  test('El tiempo de parada necesita lecturas reales durante el umbral', () {
    final result = report([
      fix(0, speed: 0),
      fix(120, speed: 1, latitude: 0.0001),
      fix(240, speed: 0),
      fix(300, speed: 0),
    ], nowSeconds: 300);
    expect(result.status, JourneyStatus.stopped);
    expect(result.stationaryFor, const Duration(minutes: 5));
    expect(result.events.single.kind, JourneyEventKind.stop);
  });

  test('El reloj no convierte una única lectura detenida en parada', () {
    final result = report(
      [fix(0, speed: 0)],
      nowSeconds: 120,
      route: plan(stopMinutes: 1),
    );
    expect(result.status, JourneyStatus.following);
    expect(result.stationaryFor, Duration.zero);
    expect(result.events, isEmpty);
  });

  test('Un hueco corta tanto la ventana estacionaria como el desvío', () {
    final result = report(
      [fix(0, latitude: 0.003, speed: 0), fix(240, latitude: 0.003, speed: 0)],
      nowSeconds: 240,
      route: plan(stopMinutes: 1),
    );
    expect(result.status, JourneyStatus.following);
    expect(result.stationaryFor, Duration.zero);
    expect(result.detail, contains('por confirmar'));
    expect(result.events.map((event) => event.kind), [
      JourneyEventKind.signalGap,
      JourneyEventKind.resumed,
    ]);
  });

  test('Moverse más de 30 m o superar 2 km/h reinicia la parada', () {
    final moved = report(
      [fix(0, speed: 0), fix(60, speed: 0, longitude: 0.011)],
      nowSeconds: 60,
      route: plan(stopMinutes: 1),
    );
    expect(moved.status, JourneyStatus.following);
    expect(moved.stationaryFor, Duration.zero);
    final spedUp = report(
      [fix(0, speed: 0), fix(60, speed: 3)],
      nowSeconds: 60,
      route: plan(stopMinutes: 1),
    );
    expect(spedUp.status, JourneyStatus.following);
    expect(spedUp.stationaryFor, isNull);
  });

  test('Ignora fechas futuras fuera de la tolerancia y ordena lecturas', () {
    final result = report([
      fix(60),
      fix(151, latitude: 0.003),
      fix(20),
      fix(300, latitude: 0.003),
    ]);
    expect(result.status, JourneyStatus.following);
    expect(result.latest?.recordedAt, start.add(const Duration(seconds: 60)));
    expect(result.events, isEmpty);
  });

  test('Acepta hasta 30 s de diferencia de reloj sin inventar un hueco', () {
    final result = report([fix(150)]);
    expect(result.status, JourneyStatus.following);
    expect(result.events, isEmpty);
  });

  test('No cuenta marcas de tiempo repetidas como dos observaciones', () {
    final result = report([
      fix(60, latitude: 0.003, id: 1),
      fix(60, latitude: 0.003, id: 2),
    ]);
    expect(result.status, JourneyStatus.following);
    expect(result.events, isEmpty);
  });

  test('Proyecta bien una ruta que atraviesa el antimeridiano', () {
    final result = report(
      [fix(30, longitude: 180)],
      route: plan(
        reference: const [RoutePoint(0, 179.99), RoutePoint(0, -179.99)],
      ),
    );
    expect(result.status, JourneyStatus.following);
    expect(result.distanceFromRouteMeters, closeTo(0, 0.01));
    expect(result.progressPercent, closeTo(50, 0.01));
  });

  test('Fuera de los extremos calcula distancia al extremo de la ruta', () {
    final result = report([fix(30, longitude: 0.03)]);
    expect(result.distanceFromRouteMeters, closeTo(1111.95, 1));
    expect(result.progressPercent, 100);
    expect(report([fix(30, longitude: -0.01)]).progressPercent, 0);
  });

  test('El progreso usa la longitud acumulada de una polilínea', () {
    final result = report(
      [fix(30, latitude: 0.01, longitude: 0.01)],
      route: plan(
        reference: const [
          RoutePoint(0, 0),
          RoutePoint(0, 0.01),
          RoutePoint(0.02, 0.01),
        ],
      ),
    );
    expect(result.progressPercent, closeTo(66.667, 0.01));
    expect(result.distanceFromRouteMeters, closeTo(0, 0.01));
  });

  test(
    'Los eventos son deterministas y no duplican una alerta persistente',
    () {
      final positions = [
        fix(10, latitude: 0.003),
        fix(20, latitude: 0.003),
        fix(30, latitude: 0.003),
      ];
      final first = report(positions);
      final second = report(positions.reversed.toList());
      expect(first.events.length, 1);
      expect(first.events.single.kind, second.events.single.kind);
      expect(first.events.single.occurredAt, second.events.single.occurredAt);
      expect(first.events.single.description, second.events.single.description);
    },
  );

  test('Conserva solo los 30 eventos más recientes', () {
    final positions = List.generate(
      80,
      (index) => fix(index * 10, latitude: index % 4 < 2 ? 0.003 : 0),
    );
    final result = report(positions, nowSeconds: 790);
    expect(result.events.length, 30);
    expect(result.events.first.occurredAt.isAfter(start), isTrue);
    expect(result.events.last.kind, JourneyEventKind.resumed);
  });

  test('El plan vuelve de JSON, normaliza nombre y preserva UTC', () {
    final original = plan();
    final restored = JourneyPlan.fromJson(original.toJson());
    expect(restored.toJson(), original.toJson());
    expect(restored.createdAt.isUtc, isTrue);
    expect(restored.reference, hasLength(2));
    expect(
      () => restored.reference.add(const RoutePoint(1, 1)),
      throwsUnsupportedError,
    );
  });

  test('Rechaza coordenadas JSON inválidas', () {
    for (final invalid in [
      {'latitude': 91, 'longitude': 0},
      {'latitude': 0, 'longitude': 181},
      {'latitude': double.nan, 'longitude': 0},
      {'latitude': 0, 'longitude': double.infinity},
      {'latitude': '0', 'longitude': 0},
    ]) {
      expect(() => RoutePoint.fromJson(invalid), throwsFormatException);
    }
  });

  test('Rechaza planes sin geometría útil y opciones fuera de rango', () {
    for (final patch in <Map<String, dynamic>>[
      {'name': ''},
      {'name': 'x' * 61},
      {'reference': []},
      {
        'reference': [
          {'latitude': 0, 'longitude': 0},
          {'latitude': 0, 'longitude': 0},
        ],
      },
      {
        'reference': [
          {'latitude': 0, 'longitude': 180},
          {'latitude': 0, 'longitude': -180},
        ],
      },
      {
        'reference': List.generate(
          1001,
          (i) => {'latitude': 0, 'longitude': i / 100},
        ),
      },
      {
        'reference': [0, 1],
      },
      {'corridor_meters': 49},
      {'corridor_meters': 2001},
      {'corridor_meters': double.infinity},
      {'stop_minutes': 0},
      {'stop_minutes': 61},
      {'stop_minutes': 1.5},
      {'silence_minutes': 0},
      {'silence_minutes': 31},
      {'created_at': '2026-02-30T12:00:00Z'},
      {'created_at': '2026-10-16T12:00:00'},
    ]) {
      expect(
        () => JourneyPlan.fromJson({...plan().toJson(), ...patch}),
        throwsFormatException,
        reason: '$patch',
      );
    }
  });

  test('Valida coordenadas aun cuando llegan por el constructor const', () {
    expect(
      () => plan(reference: const [RoutePoint(91, 0), RoutePoint(0, 1)]),
      throwsFormatException,
    );
  });
}
