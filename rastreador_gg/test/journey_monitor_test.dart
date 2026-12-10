import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:ruta_esp32/data/tracker_controller.dart';
import 'package:ruta_esp32/journey/journey_analysis.dart';
import 'package:ruta_esp32/journey/journey_monitor.dart';
import 'package:ruta_esp32/models/app_settings.dart';
import 'package:ruta_esp32/models/gps_position.dart';

final _time = DateTime.utc(2026, 10, 16, 18);
const _realSettings = AppSettings(
  demoMode: false,
  apiUrl: 'https://gps.example.com',
);

void main() {
  test('conserva ruta y fecha de inicio al volver a abrir la app', () async {
    final tracker = _Tracker();
    final store = _Store();
    final first = _monitor(tracker, store);
    await first.initialize();
    await first.savePlan(_plan('Casa a escuela'));
    expect(first.active, isFalse);
    await first.start();
    expect(first.active, isTrue);
    expect(first.report!.status, JourneyStatus.waiting);
    first.dispose();

    final reopened = _monitor(tracker, store);
    addTearDown(reopened.dispose);
    addTearDown(tracker.dispose);
    await reopened.initialize();
    expect(reopened.plan!.name, 'Casa a escuela');
    expect(reopened.startedAt, _time);
    expect(reopened.active, isTrue);
    expect(store.values.values.single, isNot(contains('sensitive-token')));
  });

  test(
    'detener conserva la ruta; guardar otra cierra la sesión; borrar elimina',
    () async {
      final tracker = _Tracker();
      final store = _Store();
      final monitor = _monitor(tracker, store);
      addTearDown(monitor.dispose);
      addTearDown(tracker.dispose);
      await monitor.initialize();
      await monitor.savePlan(_plan('Escuela'));
      await monitor.start();
      await monitor.stop();
      expect(monitor.active, isFalse);
      expect(monitor.plan!.name, 'Escuela');
      expect(monitor.report, isNull);
      await monitor.start();
      await monitor.savePlan(_plan('Trabajo'));
      expect(monitor.active, isFalse);
      expect(monitor.startedAt, isNull);
      expect(monitor.plan!.name, 'Trabajo');
      await monitor.deletePlan();
      expect(monitor.plan, isNull);
      expect(store.values, isEmpty);
    },
  );

  test(
    'iniciar requiere una ruta y una lectura reciente sin caché obsoleta',
    () async {
      final tracker = _Tracker();
      final store = _Store();
      final monitor = _monitor(tracker, store);
      addTearDown(monitor.dispose);
      addTearDown(tracker.dispose);
      await monitor.initialize();
      await monitor.start();
      expect(monitor.error, contains('Guarda una ruta'));
      expect(store.writes, 0);
      await monitor.savePlan(_plan('Prueba'));
      tracker.stale = true;
      await monitor.start();
      expect(monitor.active, isFalse);
      expect(monitor.error, contains('ubicación reciente'));
      tracker.stale = false;
      tracker.replacePositions([
        _fix(_time.subtract(const Duration(minutes: 4))),
      ]);
      await monitor.start();
      expect(monitor.active, isFalse);
      tracker.replacePositions([_fix(_time.add(const Duration(minutes: 4)))]);
      await monitor.start();
      expect(monitor.active, isFalse);
      expect(store.writes, 1);
    },
  );

  test(
    'los cuatro escenarios usan el motor y no alteran datos ni sesión guardada',
    () async {
      final tracker = _Tracker(const AppSettings());
      final store = _Store();
      final monitor = _monitor(tracker, store);
      addTearDown(monitor.dispose);
      addTearDown(tracker.dispose);
      await monitor.initialize();
      await monitor.savePlan(_plan('Mi ruta real'));
      final positions = tracker.positions;
      final saved = Map<String, String>.of(store.values);
      for (final scenario in JourneyDemoScenario.values) {
        monitor.previewDemo(scenario);
        expect(monitor.isPreview, isTrue);
        expect(monitor.report!.status.name, scenario.name);
        if (scenario == JourneyDemoScenario.following) {
          expect(monitor.report!.events, isEmpty);
        }
        expect(monitor.plan!.name, 'Mi ruta real');
        expect(monitor.active, isFalse);
        expect(monitor.startedAt, isNull);
        expect(identical(tracker.positions, positions), isTrue);
        expect(store.values, saved);
      }
      monitor.clearPreview();
      expect(monitor.isPreview, isFalse);
      expect(monitor.report, isNull);
      monitor.previewDemo(JourneyDemoScenario.following);
      await monitor.savePlan(_plan('Nueva ruta'));
      expect(monitor.isPreview, isFalse);
      monitor.previewDemo(JourneyDemoScenario.following);
      await monitor.start();
      expect(monitor.isPreview, isFalse);
      expect(monitor.active, isTrue);
    },
  );

  test(
    'un origen real rechaza los ejemplos y conserva su telemetría',
    () async {
      final tracker = _Tracker();
      final store = _Store();
      final monitor = _monitor(tracker, store);
      addTearDown(monitor.dispose);
      addTearDown(tracker.dispose);
      await monitor.initialize();
      final positions = tracker.positions;
      monitor.previewDemo(JourneyDemoScenario.deviated);
      expect(monitor.isPreview, isFalse);
      expect(monitor.error, contains('modo demostración'));
      expect(identical(tracker.positions, positions), isTrue);
      expect(store.writes, 0);
    },
  );

  test(
    'ruta y sesión se separan por API, dispositivo y modo de demostración',
    () async {
      final tracker = _Tracker();
      final store = _Store();
      final monitor = _monitor(tracker, store);
      addTearDown(monitor.dispose);
      addTearDown(tracker.dispose);
      await monitor.initialize();
      await monitor.savePlan(_plan('Servidor A'));
      await monitor.start();
      tracker.replaceSettings(
        _realSettings.copyWith(alias: 'Otro nombre', largeText: true),
      );
      expect(monitor.active, isTrue);
      expect(monitor.plan!.name, 'Servidor A');

      for (final source in [
        _realSettings.copyWith(apiUrl: 'https://otro.example.com'),
        _realSettings.copyWith(deviceId: 'esp32-002'),
        _realSettings.copyWith(demoMode: true),
      ]) {
        tracker.replaceSettings(source);
        expect(monitor.plan, isNull);
        expect(monitor.startedAt, isNull);
        expect(monitor.isLoading, isTrue);
        await _settle();
        expect(monitor.active, isFalse);
        expect(monitor.plan, isNull);
      }
      tracker.replaceSettings(_realSettings);
      await _settle();
      expect(monitor.plan!.name, 'Servidor A');
      expect(monitor.startedAt, _time);
      expect(monitor.active, isTrue);
    },
  );

  test(
    'una lectura local tardía de otro origen no reemplaza el plan actual',
    () async {
      final tracker = _Tracker();
      final held = Completer<String?>();
      final store = _Store()..heldReads[_source(_realSettings)] = held;
      final monitor = _monitor(tracker, store);
      addTearDown(monitor.dispose);
      addTearDown(tracker.dispose);
      final initialization = monitor.initialize();
      await _settle();
      final next = _realSettings.copyWith(deviceId: 'esp32-002');
      tracker.replaceSettings(next);
      await _settle();
      await monitor.savePlan(_plan('Dispositivo nuevo'));
      held.complete(_snapshot(_realSettings, _plan('Lectura antigua')));
      await initialization;
      expect(monitor.plan!.name, 'Dispositivo nuevo');
      expect(monitor.sourceLabel, contains('esp32-002'));
    },
  );

  test('volver al origen espera a su escritura pendiente y descarta cargas intermedias', () async {
    final tracker = _Tracker();
    final held = Completer<void>();
    final store = _Store()..heldWrite = held;
    final monitor = _monitor(tracker, store);
    addTearDown(monitor.dispose);
    addTearDown(tracker.dispose);
    await monitor.initialize();
    final saving = monitor.savePlan(_plan('Escritura pendiente'));
    await _settle();
    tracker.replaceSettings(_realSettings.copyWith(deviceId: 'esp32-002'));
    tracker.replaceSettings(_realSettings);
    expect(monitor.plan, isNull);
    expect(monitor.isLoading, isTrue);
    held.complete();
    await saving;
    await _settle();
    expect(monitor.plan!.name, 'Escritura pendiente');
    expect(monitor.isLoading, isFalse);
    expect(monitor.busy, isFalse);
  });

  test(
    'serializa guardados concurrentes y conserva el último snapshot',
    () async {
      final tracker = _Tracker();
      final held = Completer<void>();
      final store = _Store()..heldWrite = held;
      final monitor = _monitor(tracker, store);
      addTearDown(monitor.dispose);
      addTearDown(tracker.dispose);
      await monitor.initialize();
      final first = monitor.savePlan(_plan('Primera'));
      final second = monitor.savePlan(_plan('Segunda'));
      await _settle();
      expect(store.writes, 1);
      expect(monitor.busy, isTrue);
      expect(monitor.plan!.name, 'Segunda');
      held.complete();
      await Future.wait([first, second]);
      expect(store.writes, 2);
      expect(
        _object(jsonDecode(store.values.values.single))['plan']['name'],
        'Segunda',
      );
      expect(monitor.busy, isFalse);
    },
  );

  test(
    'un guardado fallido restaura el estado confirmado y permite reintentar',
    () async {
      final tracker = _Tracker();
      final store = _Store();
      final monitor = _monitor(tracker, store);
      addTearDown(monitor.dispose);
      addTearDown(tracker.dispose);
      await monitor.initialize();
      await monitor.savePlan(_plan('Confirmada'));
      store.failNextWrite = true;
      await monitor.savePlan(_plan('Fallida'));
      expect(monitor.plan!.name, 'Confirmada');
      expect(monitor.error, contains('No se pudo guardar'));
      expect(monitor.busy, isFalse);
      await monitor.savePlan(_plan('Reintento'));
      expect(monitor.plan!.name, 'Reintento');
      expect(monitor.error, isNull);
    },
  );

  test('una ruta guardada dañada no inicia una sesión', () async {
    final tracker = _Tracker();
    final store = _Store()..values[_source(_realSettings)] = '{incompleto';
    final monitor = _monitor(tracker, store);
    addTearDown(monitor.dispose);
    addTearDown(tracker.dispose);
    await monitor.initialize();
    expect(monitor.active, isFalse);
    expect(monitor.plan, isNull);
    expect(monitor.isLoading, isFalse);
    expect(monitor.error, contains('No se pudo leer'));
    await monitor.savePlan(_plan('Recuperada'));
    expect(monitor.error, isNull);
  });

  test(
    'leer report reutiliza la caché sin emitir notificaciones ni recalcular',
    () async {
      final tracker = _Tracker();
      final monitor = _monitor(tracker, _Store());
      addTearDown(monitor.dispose);
      addTearDown(tracker.dispose);
      await monitor.initialize();
      await monitor.savePlan(_plan('Ruta en caché'));
      await monitor.start();
      tracker.replacePositions([_fix(_time)]);
      final first = monitor.report;
      var notifications = 0;
      monitor.addListener(() => notifications++);
      for (var i = 0; i < 20; i++) {
        expect(identical(monitor.report, first), isTrue);
      }
      expect(notifications, 0);
      expect(monitor.analyzing, isFalse);
      tracker.replacePositions([_fix(_time.add(const Duration(seconds: 1)))]);
      expect(identical(monitor.report, first), isFalse);
      expect(notifications, 1);
    },
  );

  test(
    'un único worker descarta la respuesta vieja y combina cambios pendientes',
    () async {
      final tracker = _Tracker();
      final analysis = _ControlledAnalysis();
      final monitor = JourneyMonitor(
        tracker: tracker,
        store: _Store(),
        now: () => _time,
        enableTimer: false,
        backgroundAnalysis: analysis.run,
      );
      addTearDown(monitor.dispose);
      addTearDown(tracker.dispose);
      await monitor.initialize();
      await monitor.savePlan(_largePlan());
      await monitor.start();
      tracker.replacePositions(_largePositions(1));
      expect(monitor.analyzing, isTrue);
      expect(monitor.report, isNull);
      expect(analysis.calls, hasLength(1));
      tracker.replacePositions(_largePositions(2001));
      tracker.replacePositions(_largePositions(4001));
      expect(analysis.calls, hasLength(1));
      analysis.calls.first.complete();
      await _settle();
      expect(analysis.calls, hasLength(2));
      expect(analysis.calls.last.positions.first.id, 4001);
      expect(monitor.report, isNull);
      expect(monitor.analyzing, isTrue);
      analysis.calls.last.complete();
      await _settle();
      expect(monitor.analyzing, isFalse);
      expect(monitor.report!.latest!.id, 5000);
    },
  );

  test('un análisis que termina tras cambiar de origen no sustituye su nuevo informe', () async {
    final tracker = _Tracker();
    final analysis = _ControlledAnalysis();
    final monitor = JourneyMonitor(
      tracker: tracker,
      store: _Store(),
      now: () => _time,
      enableTimer: false,
      backgroundAnalysis: analysis.run,
    );
    addTearDown(monitor.dispose);
    addTearDown(tracker.dispose);
    await monitor.initialize();
    await monitor.savePlan(_largePlan());
    await monitor.start();
    tracker.replacePositions(_largePositions(1));
    tracker.replacePositions(_largePositions(2001));
    tracker.replaceSettings(_realSettings.copyWith(deviceId: 'otro-esp32'));
    expect(monitor.report, isNull);
    expect(monitor.analyzing, isFalse);
    await _settle();
    await monitor.savePlan(_plan('Otro dispositivo'));
    await monitor.start();
    tracker.replacePositions([_fix(_time)]);
    final current = monitor.report;
    expect(current!.status, JourneyStatus.following);
    analysis.calls.single.complete();
    await _settle();
    expect(analysis.calls, hasLength(1));
    expect(identical(monitor.report, current), isTrue);
    expect(monitor.analyzing, isFalse);
  });

  test(
    'compute procesa una ruta grande y devuelve el informe vigente',
    () async {
      final tracker = _Tracker();
      final monitor = _monitor(tracker, _Store());
      addTearDown(monitor.dispose);
      addTearDown(tracker.dispose);
      await monitor.initialize();
      await monitor.savePlan(_largePlan());
      await monitor.start();
      tracker.replacePositions(_largePositions(1));
      expect(monitor.report, isNull);
      expect(monitor.analyzing, isTrue);
      final deadline = DateTime.now().add(const Duration(seconds: 10));
      while (monitor.analyzing && DateTime.now().isBefore(deadline)) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      expect(monitor.analyzing, isFalse);
      expect(monitor.error, isNull);
      expect(monitor.report!.status, JourneyStatus.following);
      expect(monitor.report!.latest!.id, 1000);
      final cached = monitor.report;
      expect(identical(monitor.report, cached), isTrue);
    },
  );

  testWidgets(
    'solo actualiza por reloj en primer plano y evalúa el silencio al regresar',
    (tester) async {
      var now = _time;
      final tracker = _Tracker();
      final store = _Store();
      final monitor = JourneyMonitor(
        tracker: tracker,
        store: store,
        now: () => now,
      );
      await monitor.initialize();
      await monitor.savePlan(_plan('Sesión abierta'));
      await monitor.start();
      now = now.add(const Duration(seconds: 1));
      tracker.replacePositions([_fix(now)]);
      expect(monitor.report!.status, JourneyStatus.following);
      var notifications = 0;
      monitor.addListener(() => notifications++);
      await tester.pump(const Duration(seconds: 15));
      expect(notifications, 1);
      monitor.setForeground(false);
      now = now.add(const Duration(minutes: 4));
      await tester.pump(const Duration(minutes: 1));
      expect(notifications, 1);
      monitor.setForeground(true);
      expect(notifications, 2);
      expect(monitor.report!.status, JourneyStatus.noSignal);
      await tester.pump(const Duration(seconds: 15));
      expect(notifications, 3);
      monitor.dispose();
      tracker.dispose();
    },
  );
}

JourneyMonitor _monitor(_Tracker tracker, _Store store) => JourneyMonitor(
  tracker: tracker,
  store: store,
  now: () => _time,
  enableTimer: false,
);

JourneyPlan _plan(String name) => JourneyPlan(
  name: name,
  reference: const [RoutePoint(19.426, -99.175), RoutePoint(19.426, -99.165)],
  createdAt: _time,
);

JourneyPlan _largePlan() => JourneyPlan(
  name: 'Ruta de 50 puntos',
  reference: List.generate(
    50,
    (index) => RoutePoint(19.426, -99.175 + index * 0.0002),
  ),
  createdAt: _time,
);

List<GpsPosition> _largePositions(int firstId) => List.generate(
  1000,
  (index) => GpsPosition(
    id: firstId + index,
    latitude: 19.426,
    longitude: -99.175 + index * 0.000008,
    recordedAt: _time.add(Duration(milliseconds: index)),
    speedKmh: 12,
  ),
);

GpsPosition _fix(DateTime time) => GpsPosition(
  id: 1,
  latitude: 19.426,
  longitude: -99.17,
  recordedAt: time,
  speedKmh: 12,
);

String _source(AppSettings settings) =>
    jsonEncode([settings.demoMode, settings.apiUrl, settings.deviceId]);

String _snapshot(AppSettings settings, JourneyPlan plan) => jsonEncode({
  'version': 1,
  'source': _source(settings),
  'plan': plan.toJson(),
});

Map<String, dynamic> _object(dynamic value) => value as Map<String, dynamic>;

Future<void> _settle() async {
  for (var i = 0; i < 5; i++) {
    await Future<void>.delayed(Duration.zero);
  }
}

class _Tracker extends TrackerController {
  _Tracker([this._settings = _realSettings]) : super(enablePolling: false);

  AppSettings _settings;
  List<GpsPosition> _positions = [
    _fix(_time.subtract(const Duration(seconds: 1))),
  ];
  bool stale = false;

  @override
  AppSettings get settings => _settings;
  @override
  List<GpsPosition> get positions => _positions;
  @override
  GpsPosition? get latest => _positions.isEmpty ? null : _positions.last;
  @override
  bool get initialized => true;
  @override
  bool get isStale => stale;
  @override
  String get readToken => 'sensitive-token';

  void replaceSettings(AppSettings value) {
    _settings = value;
    notifyListeners();
  }

  void replacePositions(List<GpsPosition> value) {
    _positions = List.unmodifiable(value);
    notifyListeners();
  }
}

class _Store implements JourneyStore {
  final Map<String, String> values = {};
  final Map<String, Completer<String?>> heldReads = {};
  Completer<void>? heldWrite;
  bool failNextWrite = false;
  int writes = 0;

  @override
  Future<String?> read(String source) async {
    final held = heldReads.remove(source);
    return held == null ? values[source] : held.future;
  }

  @override
  Future<void> write(String source, String json) async {
    writes++;
    final held = heldWrite;
    heldWrite = null;
    if (held != null) await held.future;
    if (failNextWrite) {
      failNextWrite = false;
      throw StateError('Escritura fallida');
    }
    values[source] = json;
  }

  @override
  Future<void> delete(String source) async {
    values.remove(source);
  }
}

class _ControlledAnalysis {
  final List<_AnalysisCall> calls = [];

  Future<JourneyReport> run(
    JourneyPlan plan,
    List<GpsPosition> positions,
    DateTime now,
    DateTime startedAt,
  ) {
    final call = _AnalysisCall(plan, positions, now, startedAt);
    calls.add(call);
    return call.result.future;
  }
}

class _AnalysisCall {
  _AnalysisCall(this.plan, this.positions, this.now, this.startedAt);

  final JourneyPlan plan;
  final List<GpsPosition> positions;
  final DateTime now;
  final DateTime startedAt;
  final Completer<JourneyReport> result = Completer<JourneyReport>();

  void complete() => result.complete(
    analyzeJourney(
      plan: plan,
      positions: positions,
      now: now,
      startedAt: startedAt,
    ),
  );
}
