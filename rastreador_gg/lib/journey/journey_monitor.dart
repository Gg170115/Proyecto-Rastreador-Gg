import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../data/tracker_controller.dart';
import '../models/app_settings.dart';
import '../models/gps_position.dart';
import 'journey_analysis.dart';

abstract class JourneyStore {
  Future<String?> read(String source);
  Future<void> write(String source, String json);
  Future<void> delete(String source);
}

class LocalJourneyStore implements JourneyStore {
  String _key(String source) =>
      'gg.journey.v1.${base64Url.encode(utf8.encode(source))}';

  @override
  Future<String?> read(String source) async =>
      (await SharedPreferences.getInstance()).getString(_key(source));

  @override
  Future<void> write(String source, String json) async {
    if (!await (await SharedPreferences.getInstance()).setString(
      _key(source),
      json,
    )) {
      throw StateError('No se pudo guardar la ruta en este teléfono.');
    }
  }

  @override
  Future<void> delete(String source) async {
    if (!await (await SharedPreferences.getInstance()).remove(_key(source))) {
      throw StateError('No se pudo borrar la ruta en este teléfono.');
    }
  }
}

enum JourneyDemoScenario { following, deviated, stopped, noSignal }

typedef JourneyBackgroundAnalysis = Future<JourneyReport> Function(
  JourneyPlan plan,
  List<GpsPosition> positions,
  DateTime now,
  DateTime startedAt,
);

/// Sesión local de Ruta acompañada. Se evalúa mientras la app está abierta.
///
/// Cada origen conserva su propia ruta y fecha de inicio. Los ejemplos tienen
/// datos independientes y nunca reemplazan las lecturas del rastreador.
class JourneyMonitor extends ChangeNotifier {
  static const _analysisFailure =
      'No se pudo analizar la ruta. Actualiza para volver a intentar.';

  JourneyMonitor({
    required TrackerController tracker,
    JourneyStore? store,
    DateTime Function()? now,
    @visibleForTesting JourneyBackgroundAnalysis? backgroundAnalysis,
    this.enableTimer = true,
  }) : _tracker = tracker,
       _store = store ?? LocalJourneyStore(),
       _now = now ?? DateTime.now,
       _backgroundAnalysis = backgroundAnalysis ?? _computeJourney,
       _source = _sourceFor(tracker.settings) {
    _tracker.addListener(_trackerChanged);
  }

  final TrackerController _tracker;
  final JourneyStore _store;
  final DateTime Function() _now;
  final JourneyBackgroundAnalysis _backgroundAnalysis;
  final bool enableTimer;
  String _source;
  JourneyPlan? _plan;
  DateTime? _startedAt;
  JourneyPlan? _savedPlan;
  DateTime? _savedStartedAt;
  JourneyPlan? _previewPlan;
  List<GpsPosition> _previewPositions = const [];
  DateTime? _previewStartedAt;
  String? _error;
  bool _initialized = false;
  bool _isLoading = false;
  bool _busy = false;
  bool _foreground = true;
  bool _disposed = false;
  int _generation = 0;
  int _revision = 0;
  int _analysisRevision = 0;
  JourneyReport? _report;
  bool _analyzing = false;
  bool _workerRunning = false;
  _AnalysisRequest? _queuedAnalysis;
  Timer? _timer;
  Future<void>? _initializeTask;
  Future<void> _persistenceTail = Future<void>.value();

  JourneyPlan? get plan => _plan;
  DateTime? get startedAt => _startedAt;
  bool get active => _plan != null && _startedAt != null;
  bool get isLoading => _isLoading;
  bool get busy => _busy;
  bool get analyzing => _analyzing;
  String? get error => _error;
  bool get isPreview => _previewPlan != null;
  String get sourceLabel => _tracker.settings.demoMode
      ? 'Demostración · ${_tracker.settings.deviceId}'
      : '${_tracker.settings.deviceId} · ${Uri.tryParse(_tracker.settings.apiUrl)?.host ?? ''}';

  JourneyReport? get report => _report;

  static String _sourceFor(AppSettings settings) =>
      jsonEncode([settings.demoMode, settings.apiUrl, settings.deviceId]);

  Future<void> initialize() => _initializeTask ??= _initialize();

  Future<void> _initialize() async {
    if (_disposed) return;
    if (!_tracker.initialized) {
      throw StateError(
        'Primero debe inicializarse la conexión del rastreador.',
      );
    }
    _initialized = true;
    await _switchSource(_sourceFor(_tracker.settings));
  }

  void _trackerChanged() {
    if (_disposed || !_initialized) return;
    final source = _sourceFor(_tracker.settings);
    if (source != _source) {
      unawaited(_switchSource(source));
    } else {
      _refreshReport();
      _notify();
    }
  }

  Future<void> _switchSource(String source) async {
    final generation = ++_generation;
    _source = source;
    _revision++;
    _plan = null;
    _startedAt = null;
    _savedPlan = null;
    _savedStartedAt = null;
    _resetPreview();
    _busy = false;
    _isLoading = true;
    _error = null;
    _refreshReport();
    _scheduleTimer();
    _notify();
    bool current() => !_disposed && generation == _generation;
    try {
      // Volver a un origen espera a que termine su último guardado.
      await _persistenceTail;
      if (!current()) return;
      final encoded = await _store.read(source);
      if (!current()) return;
      if (encoded != null) {
        final data = _object(jsonDecode(encoded));
        if (data['source'] != source || data['version'] != 1) {
          throw const FormatException('La ruta pertenece a otro dispositivo.');
        }
        final rawPlan = data['plan'];
        if (rawPlan != null) {
          _plan = JourneyPlan.fromJson(_object(rawPlan));
        }
        final rawStarted = data['started_at'];
        if (rawStarted != null) {
          if (_plan == null) {
            throw const FormatException(
              'La sesión no tiene una ruta guardada.',
            );
          }
          _startedAt = parseUtcTimestamp(rawStarted);
        }
        _savedPlan = _plan;
        _savedStartedAt = _startedAt;
      }
    } catch (_) {
      if (current()) {
        _plan = null;
        _startedAt = null;
        _error = 'No se pudo leer la ruta guardada en este teléfono. Puedes guardar una nueva.';
      }
    } finally {
      if (current()) {
        _isLoading = false;
        _refreshReport();
        _scheduleTimer();
        _notify();
      }
    }
  }

  Future<void> savePlan(JourneyPlan plan) async {
    if (!_ready()) return;
    // Valida también los objetos construidos directamente antes de guardarlos.
    final validated = JourneyPlan.fromJson(plan.toJson());
    await _persist(validated, null);
  }

  Future<void> start() async {
    if (!_ready()) return;
    _resetPreview();
    _refreshReport();
    _scheduleTimer();
    final plan = _plan;
    if (plan == null) {
      _error = 'Guarda una ruta antes de iniciar la sesión.';
      _notify();
      return;
    }
    final latest = _tracker.latest;
    final now = _now().toUtc();
    if (latest == null ||
        _tracker.isStale ||
        now.difference(latest.recordedAt) >
            Duration(minutes: plan.silenceMinutes) ||
        latest.recordedAt.isAfter(now.add(const Duration(seconds: 30)))) {
      _error = 'Actualiza el rastreador y espera una ubicación reciente antes de iniciar.';
      _scheduleTimer();
      _notify();
      return;
    }
    await _persist(plan, now);
  }

  Future<void> stop() async {
    if (!_ready()) return;
    await _persist(_plan, null);
  }

  Future<void> deletePlan() async {
    if (!_ready()) return;
    await _persist(null, null);
  }

  bool _ready() => !_disposed && _initialized && !_isLoading;

  Future<void> _persist(JourneyPlan? plan, DateTime? startedAt) async {
    final source = _source;
    final generation = _generation;
    final revision = ++_revision;
    _plan = plan;
    _startedAt = startedAt;
    _resetPreview();
    _busy = true;
    _error = null;
    _refreshReport();
    _scheduleTimer();
    _notify();
    final encoded = jsonEncode({
      'version': 1,
      'source': source,
      'plan': plan?.toJson(),
      if (startedAt != null) 'started_at': startedAt.toIso8601String(),
    });
    final operation = _persistenceTail.then((_) async {
      if (plan == null) {
        await _store.delete(source);
      } else {
        await _store.write(source, encoded);
      }
    });
    // Un fallo no bloquea los siguientes guardados de ningún origen.
    _persistenceTail = operation.catchError((Object _) {});
    bool current() => !_disposed && generation == _generation;
    try {
      await operation;
      if (!current()) return;
      _savedPlan = plan;
      _savedStartedAt = startedAt;
    } catch (_) {
      if (current() && revision == _revision) {
        _plan = _savedPlan;
        _startedAt = _savedStartedAt;
        _error = 'No se pudo guardar el cambio en este teléfono. Se conservó la sesión anterior.';
        _refreshReport();
      }
    } finally {
      if (current() && revision == _revision) {
        _busy = false;
        _scheduleTimer();
        _notify();
      }
    }
  }

  void previewDemo(JourneyDemoScenario scenario) {
    if (_disposed) return;
    if (!_tracker.settings.demoMode) {
      _error = 'Los ejemplos solo están disponibles en modo demostración.';
      _notify();
      return;
    }
    final now = _now().toUtc();
    _previewPlan = JourneyPlan(
      name: 'Ejemplo de ruta',
      reference: const [
        RoutePoint(19.426, -99.175),
        RoutePoint(19.426, -99.165),
      ],
      createdAt: now,
    );
    _previewPositions = List.generate(10, (index) {
      final stopped = scenario == JourneyDemoScenario.stopped;
      final outside = scenario == JourneyDemoScenario.deviated && index >= 8;
      return GpsPosition(
        id: index + 1,
        latitude: outside ? 19.432 : 19.426,
        longitude: stopped ? -99.170 : -99.175 + index * 0.0008,
        recordedAt: now.subtract(
          Duration(
            minutes:
                9 - index + (scenario == JourneyDemoScenario.noSignal ? 6 : 0),
          ),
        ),
        speedKmh: stopped ? 0 : 12,
        satellites: 12,
      );
    });
    _previewStartedAt = _previewPositions.first.recordedAt;
    _error = null;
    _refreshReport();
    _scheduleTimer();
    _notify();
  }

  void clearPreview() {
    if (_disposed || !isPreview) return;
    _resetPreview();
    _refreshReport();
    _scheduleTimer();
    _notify();
  }

  void _resetPreview() {
    _previewPlan = null;
    _previewPositions = const [];
    _previewStartedAt = null;
  }

  void setForeground(bool foreground) {
    if (_disposed || _foreground == foreground) return;
    _foreground = foreground;
    _scheduleTimer();
    if (foreground) {
      _refreshReport();
      _notify();
    }
  }

  void _scheduleTimer() {
    _timer?.cancel();
    _timer = null;
    if (_disposed ||
        !_initialized ||
        !enableTimer ||
        !_foreground ||
        (!active && !isPreview)) {
      return;
    }
    _timer = Timer.periodic(const Duration(seconds: 15), (_) {
      _refreshReport();
      _notify();
    });
  }

  void _refreshReport() {
    final revision = ++_analysisRevision;
    _queuedAnalysis = null;
    _report = null;
    _analyzing = false;
    if (_error == _analysisFailure) _error = null;
    final plan = _previewPlan ?? _plan;
    final startedAt = _previewStartedAt ?? _startedAt;
    if (_disposed || plan == null || startedAt == null) return;
    final now = _now().toUtc();
    final latestAllowed = now.add(const Duration(seconds: 30));
    final positions = List<GpsPosition>.unmodifiable(
      (isPreview ? _previewPositions : _tracker.positions).where(
        (position) =>
            !position.recordedAt.isBefore(startedAt) &&
            !position.recordedAt.isAfter(latestAllowed),
      ),
    );
    final input = _JourneyAnalysisInput(plan, positions, now, startedAt);
    if (plan.reference.length * positions.length <= 40000) {
      _report = _evaluateJourney(input);
      return;
    }
    _analyzing = true;
    final request = _AnalysisRequest(input, revision, _generation, _source);
    if (_workerRunning) {
      _queuedAnalysis = request;
    } else {
      unawaited(_runAnalysis(request));
    }
  }

  bool _currentAnalysis(_AnalysisRequest request) =>
      !_disposed &&
      request.revision == _analysisRevision &&
      request.generation == _generation &&
      request.source == _source;

  Future<void> _runAnalysis(_AnalysisRequest first) async {
    _workerRunning = true;
    var request = first;
    while (!_disposed) {
      final input = request.input;
      try {
        final result = await _backgroundAnalysis(
          input.plan,
          input.positions,
          input.now,
          input.startedAt,
        );
        if (_currentAnalysis(request)) {
          _report = result;
          _analyzing = false;
          _notify();
        }
      } catch (_) {
        if (_currentAnalysis(request)) {
          _analyzing = false;
          _error = _analysisFailure;
          _notify();
        }
      }
      final next = _queuedAnalysis;
      _queuedAnalysis = null;
      if (_disposed || next == null) break;
      request = next;
    }
    _workerRunning = false;
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _generation++;
    _analysisRevision++;
    _queuedAnalysis = null;
    _report = null;
    _analyzing = false;
    _timer?.cancel();
    _tracker.removeListener(_trackerChanged);
    super.dispose();
  }
}

class _AnalysisRequest {
  const _AnalysisRequest(
    this.input,
    this.revision,
    this.generation,
    this.source,
  );

  final _JourneyAnalysisInput input;
  final int revision;
  final int generation;
  final String source;
}

class _JourneyAnalysisInput {
  const _JourneyAnalysisInput(
    this.plan,
    this.positions,
    this.now,
    this.startedAt,
  );

  final JourneyPlan plan;
  final List<GpsPosition> positions;
  final DateTime now;
  final DateTime startedAt;
}

Future<JourneyReport> _computeJourney(
  JourneyPlan plan,
  List<GpsPosition> positions,
  DateTime now,
  DateTime startedAt,
) => compute(
  _evaluateJourney,
  _JourneyAnalysisInput(plan, positions, now, startedAt),
  debugLabel: 'Ruta acompañada',
);

JourneyReport _evaluateJourney(_JourneyAnalysisInput input) => analyzeJourney(
  plan: input.plan,
  positions: input.positions,
  now: input.now,
  startedAt: input.startedAt,
);

Map<String, dynamic> _object(dynamic value) {
  if (value is! Map<String, dynamic>) {
    throw const FormatException('Se esperaba un objeto de ruta.');
  }
  return value;
}
