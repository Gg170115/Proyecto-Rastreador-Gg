import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

import '../models/app_settings.dart';
import '../config/prototype.dart';
import '../models/gps_position.dart';

typedef ReportingSettings = ({
  int seconds,
  bool stationary,
  bool onChange,
  bool performance,
  bool led,
});
typedef ReportingState = ({
  ReportingSettings desired,
  bool confirmed,
  bool? deviceOnline,
  bool supportsModes,
  bool supportsPerformance,
  bool supportsLed,
  int? trafficBytes,
  int? trafficRequests,
});

/// Permite probar sincronización y cambios de dispositivo sin plugins nativos.
abstract class TrackerStorage {
  Future<String?> readSettings();
  Future<void> writeSettings(String value);
  Future<String?> readToken();
  Future<void> writeToken(String value);
  Future<String?> readCache(String source);
  Future<void> writeCache(String source, String value);
  Future<void> deleteCache(String source);
}

class LocalTrackerStorage implements TrackerStorage {
  static const _settingsKey = 'ruta.settings.v1';
  static const _tokenKey = 'ruta.readToken.v1';
  final FlutterSecureStorage _secure = const FlutterSecureStorage();

  String _cacheKey(String source) =>
      'ruta.positions.v1.${base64Url.encode(utf8.encode(source))}';

  @override
  Future<String?> readSettings() async =>
      (await SharedPreferences.getInstance()).getString(_settingsKey);

  @override
  Future<void> writeSettings(String value) async {
    if (!await (await SharedPreferences.getInstance()).setString(
      _settingsKey,
      value,
    )) {
      throw StateError('No se pudo guardar la configuración.');
    }
  }

  @override
  Future<String?> readToken() => _secure.read(key: _tokenKey);

  @override
  Future<void> writeToken(String value) async {
    if (value.isEmpty) {
      await _secure.delete(key: _tokenKey);
    } else {
      await _secure.write(key: _tokenKey, value: value);
    }
  }

  @override
  Future<String?> readCache(String source) async =>
      (await SharedPreferences.getInstance()).getString(_cacheKey(source));

  @override
  Future<void> writeCache(String source, String value) async {
    if (!await (await SharedPreferences.getInstance()).setString(
      _cacheKey(source),
      value,
    )) {
      throw StateError('No se pudieron guardar las ubicaciones.');
    }
  }

  @override
  Future<void> deleteCache(String source) async {
    await (await SharedPreferences.getInstance()).remove(_cacheKey(source));
  }
}

class TrackerController extends ChangeNotifier {
  TrackerController({
    http.Client? client,
    TrackerStorage? storage,
    DateTime Function()? now,
    this.enablePolling = true,
    this.requireLogin = false,
    this.loginUrl = prototypeApiUrl,
    this.requestTimeout = const Duration(seconds: 15),
  }) : _client = client ?? http.Client(),
       _ownsClient = client == null,
       _storage = storage ?? LocalTrackerStorage(),
       _now = now ?? DateTime.now;

  final http.Client _client;
  final bool _ownsClient;
  final TrackerStorage _storage;
  final DateTime Function() _now;
  final bool enablePolling;
  final bool requireLogin;
  final String loginUrl;
  final Duration requestTimeout;
  AppSettings _settings = const AppSettings();
  AppSettings _persistedSettings = const AppSettings();
  List<GpsPosition> _positions = const [];
  String _readToken = '';
  String? _persistedReadToken;
  String? _error;
  DateTime? _lastSyncedAt;
  bool _initialized = false;
  bool _demoAccessEnabled = false;
  bool _isLoading = false;
  bool _foreground = true;
  bool _disposed = false;
  bool _fromCache = false;
  int _generation = 0;
  int? _syncGeneration;
  String? _syncEpoch;
  int? _syncCursor;
  int _settingsRevision = 0;
  bool _pendingSourceChange = false;
  bool _skipCacheAfterTokenChange = false;
  int? _activeGeneration;
  bool _refreshQueued = false;
  Future<void>? _refreshTask;
  Future<void>? _initializeTask;
  Future<void> _persistenceTail = Future<void>.value();
  Future<void> _cacheTail = Future<void>.value();
  Completer<void>? _activeAbort;
  Timer? _timer;
  List<GpsPosition>? _demoRoute;
  int _demoCount = 10;

  AppSettings get settings => _settings;
  List<GpsPosition> get positions => _positions;
  GpsPosition? get latest => _positions.isEmpty ? null : _positions.last;
  GpsPosition? get latestBatteryReading {
    for (final position in _positions.reversed) {
      if (position.batteryPercent != null) return position;
    }
    return null;
  }

  bool get isLoading => _isLoading;
  bool get initialized => _initialized;
  String? get error => _error;
  DateTime? get lastSyncedAt => _lastSyncedAt;
  String get readToken => _readToken;
  bool get requiresLogin =>
      requireLogin &&
      !_demoAccessEnabled &&
      (!_readToken.startsWith('sess_') ||
          _settings.accountUsername.isEmpty ||
          _settings.apiUrl != loginUrl ||
          _settings.demoMode);
  bool get isStale =>
      !_settings.demoMode &&
      _positions.isNotEmpty &&
      (_fromCache ||
          _error != null ||
          _lastSyncedAt == null ||
          _now().toUtc().difference(_lastSyncedAt!) >
              Duration(seconds: _settings.pollSeconds * 3 + 30));

  String _source(AppSettings settings) =>
      '${settings.apiUrl}\n${settings.deviceId}';

  Future<void> initialize() => _initializeTask ??= _initialize();

  Future<void> _initialize() async {
    if (_disposed) return;
    try {
      final saved = await _storage.readSettings();
      if (saved != null) {
        _settings = AppSettings.fromJson(_object(jsonDecode(saved)));
      }
    } catch (_) {
      _error = 'No se pudo leer la configuración guardada. Se cargaron datos de prueba locales.';
      _settings = const AppSettings();
    }
    _persistedSettings = _settings;
    try {
      _readToken = (await _storage.readToken() ?? '').trim();
      _persistedReadToken = _readToken;
    } catch (_) {
      _error =
          'No se pudo leer el token seguro. Vuelve a guardarlo en Ajustes.';
    }
    if (_disposed) return;
    if (requiresLogin) {
      _positions = const [];
    } else if (_settings.demoMode) {
      _showDemo();
    } else {
      await _restoreCache(_generation, _source(_settings));
    }
    if (_disposed) return;
    _initialized = true;
    _notify();
    _schedulePolling();
    if (!requiresLogin && !_settings.demoMode && _foreground) await refresh();
  }

  Future<ReportingState> reportingRate({
    ReportingSettings? change,
    bool includeModes = true,
    bool includePerformance = false,
    bool includeLed = false,
  }) async {
    final seconds = change?.seconds;
    final token = _readToken;
    final generation = _generation;
    final origin = Uri.tryParse(_settings.apiUrl);
    if (!token.startsWith('sess_') ||
        origin == null ||
        origin.scheme != 'https' ||
        origin.host.isEmpty ||
        origin.userInfo.isNotEmpty ||
        origin.hasQuery ||
        origin.hasFragment ||
        !RegExp(r'^[A-Za-z0-9][A-Za-z0-9_-]{0,63}$')
            .hasMatch(_settings.deviceId)) {
      throw const FormatException('Inicia sesión para cambiar la frecuencia.');
    }
    const rates = [30, 60, 120, 300];
    if (seconds != null && !rates.contains(seconds)) {
      throw ArgumentError('Frecuencia no admitida');
    }
    final request =
        http.Request(
            seconds == null ? 'GET' : 'POST',
            origin.replace(path: '/v1/devices/${_settings.deviceId}/reporting'),
          )
          ..followRedirects = false
          ..headers.addAll({
            'Authorization': 'Bearer $token',
            'User-Agent': 'RastreadorGg/1.0',
            'Accept': 'application/json',
            if (seconds != null) 'Content-Type': 'application/json',
          });
    if (change != null) {
      request.body = jsonEncode({
        'seconds': change.seconds,
        if (includeModes) 'stationary': change.stationary,
        if (includeModes) 'on_change': change.onChange,
        if (includePerformance) 'performance': change.performance,
        if (includeLed) 'led': change.led,
      });
    }
    final result = await _client
        .send(request)
        .then(http.Response.fromStream)
        .timeout(requestTimeout);
    if (_disposed ||
        generation != _generation ||
        token != _readToken ||
        result.statusCode != 200) {
      throw const FormatException('No se pudo consultar la frecuencia.');
    }
    final body = _object(jsonDecode(result.body));
    final desired = body['seconds'], applied = body['applied_seconds'];
    if (desired is! int ||
        !rates.contains(desired) ||
        (applied != null && (applied is! int || !rates.contains(applied)))) {
      throw const FormatException('Frecuencia inválida.');
    }
    final stationary = body['stationary'], onChange = body['on_change'];
    final ack = body['confirmed'], online = body['device_online'];
    final performance = body['performance'], led = body['led'];
    final traffic = body['traffic_bytes'];
    final requests = body['traffic_requests'];
    final modern = stationary is bool && onChange is bool;
    return (
      desired: (
        seconds: desired,
        stationary: stationary == true,
        onChange: onChange == true,
        performance: performance == true,
        led: led == true,
      ),
      confirmed: modern ? ack == true : desired == applied,
      deviceOnline: online is bool ? online : null,
      supportsModes: modern,
      supportsPerformance: performance is bool,
      supportsLed: led is bool,
      trafficBytes: traffic is int && traffic >= 0 ? traffic : null,
      trafficRequests: requests is int && requests >= 0 ? requests : null,
    );
  }

  Future<void> signIn(String username, String password) =>
      _authenticate(username, password);

  Future<void> register(String username, String password, String pairingCode) =>
      _authenticate(username, password, pairingCode: pairingCode);

  Future<void> _authenticate(
    String username,
    String password, {
    String? pairingCode,
  }) async {
    final uri = Uri.tryParse(loginUrl);
    if (uri == null ||
        uri.scheme != 'https' ||
        uri.host.isEmpty ||
        uri.userInfo.isNotEmpty ||
        uri.hasQuery ||
        uri.hasFragment) {
      throw const FormatException(
        'Esta APK no tiene un servidor HTTPS configurado.',
      );
    }
    final generation = _generation;
    final endpoint = pairingCode == null ? 'login' : 'register';
    final request =
        http.Request('POST', Uri.parse('$loginUrl/v1/auth/$endpoint'))
          ..followRedirects = false
          ..headers.addAll({
            'Content-Type': 'application/json',
            'User-Agent': 'RastreadorGg/1.0',
          })
          ..body = jsonEncode({
            'username': username.trim().toLowerCase(),
            'password': password,
            if (pairingCode != null) 'pairing_code': pairingCode.trim(),
          });
    final response = await _client
        .send(request)
        .then(http.Response.fromStream)
        .timeout(requestTimeout);
    if (_disposed || generation != _generation) return;
    if (response.statusCode == 401) {
      throw const FormatException('Usuario o contraseña incorrectos.');
    }
    if (pairingCode != null && [400, 403, 409].contains(response.statusCode)) {
      throw FormatException(switch (response.statusCode) {
        403 => 'Código de vinculación incorrecto. Pídelo al propietario del rastreador.',
        409 => 'Ese usuario ya existe. Elige otro o inicia sesión.',
        _ => 'Usa un usuario de 3 a 40 caracteres y una contraseña de 12 a 128 caracteres.',
      });
    }
    if (response.statusCode == 429) {
      throw const FormatException(
        'Demasiados intentos. Espera un minuto y vuelve a entrar.',
      );
    }
    if (response.statusCode != 200) {
      throw const FormatException(
        'El acceso no está disponible. Intenta de nuevo en un momento.',
      );
    }
    final data = _object(jsonDecode(response.body));
    final token = data['token'];
    if (token is! String ||
        !RegExp(r'^sess_[a-f0-9]{64}$').hasMatch(token) ||
        data['username'] is! String ||
        data['device_id'] is! String ||
        !parseUtcTimestamp(data['expires_at']).isAfter(_now().toUtc())) {
      throw const FormatException('El servidor devolvió una sesión inválida.');
    }
    await updateSettings(
      _settings.copyWith(
        apiUrl: loginUrl,
        deviceId: data['device_id'],
        accountUsername: data['username'],
        demoMode: false,
      ),
      token: token,
    );
    if (_readToken != token || _persistedReadToken != token) {
      throw const FormatException(
        'No se pudo guardar la sesión en este teléfono.',
      );
    }
  }

  Future<void> enterDemo() async {
    _demoAccessEnabled = true;
    await updateSettings(_settings.copyWith(demoMode: true), token: '');
    // A storage failure should not prevent access to the local demo.
    if (!_settings.demoMode) {
      _settings = _settings.copyWith(demoMode: true);
      _readToken = '';
      _generation++;
      _cancelActiveRequest();
      _showDemo();
      _notify();
      _schedulePolling();
    }
    _notify();
  }

  void exitDemo() {
    if (!_demoAccessEnabled || !_settings.demoMode) return;
    _demoAccessEnabled = false;
    _positions = const [];
    _error = null;
    _notify();
    _schedulePolling();
  }

  Future<void> signOut() async {
    final token = _readToken;
    if (!token.startsWith('sess_')) return;
    final url = _settings.apiUrl;
    // Hide this session immediately; revocation is best effort when offline.
    final localLogout = _clearSession();
    try {
      final request = http.Request('POST', Uri.parse('$url/v1/auth/logout'))
        ..followRedirects = false
        ..headers.addAll({
          'Authorization': 'Bearer $token',
          'User-Agent': 'RastreadorGg/1.0',
        });
      await _client
          .send(request)
          .then(http.Response.fromStream)
          .timeout(const Duration(seconds: 5));
    } catch (_) {
      /* Local logout is independent of the network. */
    }
    await localLogout;
  }

  Future<void> _clearSession() async {
    final source = _source(_settings);
    final revision = ++_settingsRevision;
    final previous = _settings.copyWith(accountUsername: '');
    _generation++;
    _cancelActiveRequest();
    _readToken = '';
    _settings = previous;
    _positions = const [];
    _lastSyncedAt = null;
    _syncEpoch = null;
    _syncCursor = null;
    _fromCache = false;
    _isLoading = false;
    _pendingSourceChange = false;
    _skipCacheAfterTokenChange = false;
    _refreshQueued = false;
    _timer?.cancel();

    // Queue cleanup behind any previous writes and ahead of another login.
    final credentials = _persistenceTail.then((_) async {
      var clearedToken = false;
      try {
        await _storage.writeToken('');
        clearedToken = true;
      } catch (_) {
        /* A signed-out settings record also prevents restoring this session. */
      }
      try {
        await _storage.writeSettings(jsonEncode(previous.toJson()));
        _persistedSettings = previous;
      } catch (_) {
        if (!clearedToken) rethrow;
      } finally {
        _persistedReadToken = '';
      }
    });
    _persistenceTail = credentials.catchError((Object _) {});
    final cache = _cacheTail.then((_) => _storage.deleteCache(source));
    _cacheTail = cache.catchError((Object _) {});
    _notify();
    try {
      await Future.wait([credentials, cache]);
    } catch (_) {
      if (!_disposed && revision == _settingsRevision) {
        _error =
            'Sesión cerrada. No se pudo limpiar todo el almacenamiento local.';
        _notify();
      }
    }
  }

  Future<void> updateSettings(AppSettings value, {String? token}) async {
    final validated = AppSettings.fromJson(value.toJson());
    if (!validated.demoMode &&
        kReleaseMode &&
        validated.apiUrl.isNotEmpty &&
        Uri.parse(validated.apiUrl).scheme != 'https') {
      throw const FormatException(
        'La conexión real requiere una URL HTTPS en la app instalada.',
      );
    }
    final nextToken = token?.trim() ?? _readToken;
    final oldSource = _source(_settings);
    final nextSource = _source(validated);
    final tokenChanged = nextToken != _readToken;
    final changed =
        oldSource != nextSource ||
        validated.demoMode != _settings.demoMode ||
        tokenChanged;
    if (_disposed) return;
    if (!validated.demoMode) _demoAccessEnabled = false;
    if (changed) {
      _pendingSourceChange = true;
      _skipCacheAfterTokenChange = _skipCacheAfterTokenChange || tokenChanged;
      _generation++;
      _cancelActiveRequest();
      _positions = const [];
      _lastSyncedAt = null;
      _fromCache = false;
      _error = null;
      _isLoading = false;
    }
    _settings = validated;
    _readToken = nextToken;
    final revision = ++_settingsRevision;
    final generation = _generation;
    _timer?.cancel();
    _notify();
    try {
      final operation = _persistenceTail.then(
        (_) => _persistSnapshot(
          validated,
          nextToken,
          tokenProvided: token != null,
        ),
      );
      // Una escritura fallida no debe bloquear guardados posteriores.
      _persistenceTail = operation.catchError((Object _) {});
      await operation;
    } catch (_) {
      if (_disposed || revision != _settingsRevision) return;
      await _restorePersistedSettings();
      if (_disposed || revision != _settingsRevision) return;
      _error = 'No se pudo guardar en este teléfono. Se conservó la configuración anterior; vuelve a intentar.';
      _notify();
      _schedulePolling();
      return;
    }
    if (_disposed ||
        revision != _settingsRevision ||
        generation != _generation) {
      return;
    }
    // Un cambio visual puede llegar mientras se guarda un origen nuevo. El
    // último guardado completa también la transición y su primera consulta.
    final refreshSource = _pendingSourceChange;
    if (refreshSource) {
      if (_settings.demoMode) {
        _showDemo();
      } else if (!_skipCacheAfterTokenChange) {
        await _restoreCache(generation, nextSource, settingsRevision: revision);
      }
      if (_disposed ||
          revision != _settingsRevision ||
          generation != _generation) {
        return;
      }
      _pendingSourceChange = false;
      _skipCacheAfterTokenChange = false;
      _notify();
    }
    _schedulePolling();
    if (refreshSource && !_settings.demoMode && _foreground) await refresh();
  }

  Future<void> _persistSnapshot(
    AppSettings settings,
    String token, {
    required bool tokenProvided,
  }) async {
    final previousSettings = _persistedSettings;
    final previousToken = _persistedReadToken;
    var wroteToken = false;
    var attemptedSettings = false;
    try {
      // Un token explícito se reintenta incluso si coincide con el valor en
      // memoria. Si su lectura falló, un ajuste visual nunca borra ese secreto.
      if (tokenProvided || (previousToken != null && token != previousToken)) {
        await _storage.writeToken(token);
        wroteToken = true;
      }
      attemptedSettings = true;
      await _storage.writeSettings(jsonEncode(settings.toJson()));
    } catch (_) {
      // Los dos almacenes no ofrecen una transacción común. Restauramos el
      // snapshot conocido cuando una de las escrituras falla.
      if (wroteToken && previousToken != null) {
        try {
          await _storage.writeToken(previousToken);
        } catch (_) {
          /* Se informa el fallo original. */
        }
      }
      if (attemptedSettings) {
        try {
          await _storage.writeSettings(jsonEncode(previousSettings.toJson()));
        } catch (_) {
          /* Se informa el fallo original. */
        }
      }
      rethrow;
    }
    _persistedSettings = settings;
    if (wroteToken || previousToken != null) _persistedReadToken = token;
    if (wroteToken && previousToken != token) {
      try {
        await _storage.deleteCache(_source(settings));
      } catch (_) {
        // Esta sesión no restaurará caché al cambiar credenciales. La próxima
        // respuesta válida volverá a escribirla con datos de la fuente actual.
      }
    }
  }

  Future<void> _restorePersistedSettings() async {
    final sourceChanged =
        _source(_settings) != _source(_persistedSettings) ||
        _settings.demoMode != _persistedSettings.demoMode ||
        _readToken != (_persistedReadToken ?? '');
    _settings = _persistedSettings;
    _readToken = _persistedReadToken ?? '';
    _pendingSourceChange = false;
    _skipCacheAfterTokenChange = false;
    if (!sourceChanged) return;
    _generation++;
    _cancelActiveRequest();
    _positions = const [];
    _lastSyncedAt = null;
    _fromCache = false;
    _isLoading = false;
    if (_settings.demoMode) {
      _showDemo();
    } else {
      await _restoreCache(
        _generation,
        _source(_settings),
        settingsRevision: _settingsRevision,
      );
    }
  }

  /// La demostración avanza únicamente al pulsar actualizar; no es telemetría.
  Future<void> refresh() async {
    if (_disposed || !_initialized || requiresLogin) return;
    if (_settings.demoMode) {
      final route = _demoRoute ??= _makeDemoRoute();
      if (_demoCount < route.length) _demoCount++;
      _positions = List.unmodifiable(route.take(_demoCount));
      _error = null;
      _notify();
      return;
    }
    final running = _refreshTask;
    if (running != null) {
      if (_activeGeneration != _generation) _refreshQueued = true;
      await running;
      return;
    }
    final done = Completer<void>();
    _refreshTask = done.future;
    // Mantiene una sola petición HTTP en vuelo, incluso al cambiar de origen.
    unawaited(() async {
      try {
        do {
          _refreshQueued = false;
          _activeGeneration = _generation;
          await _fetchReal(_generation);
        } while (_refreshQueued &&
            !_disposed &&
            !_settings.demoMode &&
            _foreground);
      } finally {
        _refreshTask = null;
        _activeGeneration = null;
        done.complete();
      }
    }());
    await done.future;
  }

  Future<void> _fetchReal(int generation) async {
    final configuration = _settings;
    final token = _readToken;
    bool current() => !_disposed && generation == _generation;
    if (configuration.apiUrl.isEmpty || token.isEmpty) {
      _error =
          'Configura la URL del servidor y el token de lectura en Ajustes.';
      _notify();
      return;
    }
    if (kReleaseMode && Uri.parse(configuration.apiUrl).scheme != 'https') {
      _error =
          'La conexión real requiere HTTPS para proteger el token de lectura.';
      _notify();
      return;
    }
    _isLoading = true;
    _error = null;
    _notify();
    final abort = Completer<void>();
    _activeAbort = abort;
    try {
      final delta = _syncGeneration == generation && _syncCursor != null;
      final query = <String, String>{'limit': '1000'};
      if (delta) {
        query.addAll({'cursor': '$_syncCursor', 'epoch': _syncEpoch!});
      }
      final uri = Uri.parse(
        '${configuration.apiUrl}/v1/devices/${Uri.encodeComponent(configuration.deviceId)}/positions',
      ).replace(queryParameters: query);
      final request =
          http.AbortableRequest('GET', uri, abortTrigger: abort.future)
            ..followRedirects = false
            ..headers.addAll({
              'Authorization': 'Bearer $token',
              'Accept': 'application/json',
              'User-Agent': 'RastreadorGg/1.0',
            });
      final response = await _client
          .send(request)
          .then(http.Response.fromStream)
          .timeout(
            requestTimeout,
            onTimeout: () {
              if (!abort.isCompleted) abort.complete();
              throw TimeoutException('Se agotó el tiempo de consulta.');
            },
          );
      if (!current()) return;
      if (response.statusCode == 409 &&
          delta &&
          _object(jsonDecode(response.body))['code'] == 'sync_reset') {
        _syncCursor = null;
        _syncEpoch = null;
        _refreshQueued = true;
        return;
      }
      if (response.statusCode == 401 || response.statusCode == 403) {
        if (token.startsWith('sess_') && response.statusCode == 401) {
          _error = 'La sesión terminó. Vuelve a entrar.';
          await _clearSession();
          return;
        }
        throw const _TrackerFailure(
          'Acceso denegado. Revisa el token de lectura y el dispositivo.',
        );
      }
      if (response.statusCode == 404) {
        throw const _TrackerFailure(
          'No se encontró el dispositivo. Revisa su identificador.',
        );
      }
      if (response.statusCode != 200) {
        throw _TrackerFailure(
          'El servidor respondió con error ${response.statusCode}. Intenta más tarde.',
        );
      }
      final data = _object(jsonDecode(utf8.decode(response.bodyBytes)));
      if (data['device_id'] != configuration.deviceId ||
          data['positions'] is! List) {
        throw const FormatException(
          'Respuesta de otro dispositivo o sin posiciones.',
        );
      }
      final rawPositions = data['positions'] as List;
      if (rawPositions.length > 1000) {
        throw const FormatException(
          'La respuesta excede el límite de ubicaciones.',
        );
      }
      final incoming = rawPositions
          .map((raw) => GpsPosition.fromJson(_object(raw)))
          .toList();
      if (incoming.map((p) => p.id).toSet().length != incoming.length) {
        throw const FormatException(
          'Hay identificadores de ubicación duplicados.',
        );
      }
      final sync = data['sync'] == null ? null : _object(data['sync']);
      DateTime? cutoff;
      if (sync != null) {
        final epoch = sync['epoch'];
        final cursor = sync['cursor'];
        if (epoch is! String ||
            !RegExp(r'^[a-f0-9]{32}$').hasMatch(epoch) ||
            cursor is! int ||
            cursor < 0 ||
            cursor > 9007199254740991 ||
            sync['mode'] != (delta ? 'delta' : 'snapshot') ||
            sync['has_more'] is! bool ||
            (!delta && sync['has_more'] == true) ||
            (delta && (epoch != _syncEpoch || cursor < _syncCursor!)) ||
            (sync['has_more'] == true &&
                (incoming.isEmpty || cursor <= (_syncCursor ?? -1)))) {
          throw const FormatException('Cursor de sincronización inválido.');
        }
        cutoff = parseUtcTimestamp(sync['retained_since']);
      }
      if (incoming.isEmpty && sync == null) {
        throw const _TrackerFailure(
          'La placa aún no tiene ubicaciones. Revisa su señal GPS y vuelve a actualizar.',
        );
      }
      final merged = <int, GpsPosition>{
        if (delta && sync != null)
          for (final point in _positions) point.id: point,
        for (final point in incoming) point.id: point,
      };
      var positions = merged.values
          .where(
            (point) => cutoff == null || !point.recordedAt.isBefore(cutoff),
          )
          .toList();
      positions.sort((a, b) {
        final time = a.recordedAt.compareTo(b.recordedAt);
        return time == 0 ? a.id.compareTo(b.id) : time;
      });
      if (positions.length > 1000) {
        positions = positions.sublist(positions.length - 1000);
      }
      if (!current()) return;
      _syncGeneration = generation;
      _syncEpoch = sync?['epoch'] as String?;
      _syncCursor = sync?['cursor'] as int?;
      if (sync?['has_more'] == true) _refreshQueued = true;
      _positions = List.unmodifiable(positions);
      _lastSyncedAt = _now().toUtc();
      _fromCache = false;
      _error = null;
      try {
        final source = _source(configuration);
        final payload = jsonEncode({
          'source': source,
          'synced_at': _lastSyncedAt!.toIso8601String(),
          'positions': positions.map((p) => p.toJson()).toList(),
        });
        final save = _cacheTail.then((_) async {
          if (current()) await _storage.writeCache(source, payload);
        });
        _cacheTail = save.catchError((Object _) {});
        await save;
      } catch (_) {
        if (current()) {
          _error = 'Ubicaciones recibidas, pero no se pudieron guardar en este teléfono.';
        }
      }
    } on TimeoutException {
      if (current()) _error = 'El servidor tardó demasiado. Revisa tu conexión y vuelve a intentar.';
    } on _TrackerFailure catch (failure) {
      if (current()) _error = failure.message;
    } on FormatException {
      if (current()) _error = 'El servidor devolvió datos GPS inválidos. Revisa la configuración de la placa y la API.';
    } on http.ClientException {
      if (current()) _error = 'No se pudo conectar al servidor. Revisa internet, la URL y el certificado HTTPS.';
    } catch (_) {
      if (current()) _error = 'No se pudo consultar el dispositivo. Revisa tu conexión y vuelve a intentar.';
    } finally {
      if (identical(_activeAbort, abort)) _activeAbort = null;
      if (current()) {
        _isLoading = false;
        _notify();
      }
    }
  }

  Future<void> _restoreCache(
    int generation,
    String source, {
    int? settingsRevision,
  }) async {
    bool current() =>
        !_disposed &&
        generation == _generation &&
        (settingsRevision == null || settingsRevision == _settingsRevision);
    try {
      final encoded = await _storage.readCache(source);
      if (encoded == null || !current()) return;
      final data = _object(jsonDecode(encoded));
      if (data['source'] != source || data['positions'] is! List) {
        throw const FormatException('Origen de caché inválido.');
      }
      final raw = data['positions'] as List;
      if (raw.length > 1000) {
        throw const FormatException('Caché demasiado grande.');
      }
      final saved =
          raw.map((item) => GpsPosition.fromJson(_object(item))).toList()
            ..sort((a, b) => a.recordedAt.compareTo(b.recordedAt));
      final syncedAt = parseUtcTimestamp(data['synced_at']);
      if (!current()) return;
      _positions = List.unmodifiable(saved);
      _lastSyncedAt = syncedAt;
      _fromCache = true;
    } catch (_) {
      // Un archivo local incompleto no debe impedir abrir ni sincronizar la app.
      try {
        await _storage.deleteCache(source);
      } catch (_) {
        /* Se reintentará al guardar. */
      }
    }
  }

  void setForeground(bool foreground) {
    if (_disposed || _foreground == foreground) return;
    _foreground = foreground;
    _schedulePolling();
    if (foreground && _initialized && !_settings.demoMode) unawaited(refresh());
  }

  void _schedulePolling() {
    _timer?.cancel();
    _timer = null;
    if (_disposed ||
        !enablePolling ||
        requiresLogin ||
        !_initialized ||
        !_foreground ||
        _settings.demoMode) {
      return;
    }
    _timer = Timer.periodic(Duration(seconds: _settings.pollSeconds), (_) {
      if (!_isLoading) unawaited(refresh());
    });
  }

  void _showDemo() {
    final route = _demoRoute ??= _makeDemoRoute();
    _positions = List.unmodifiable(route.take(_demoCount));
    _lastSyncedAt = null;
    _fromCache = false;
  }

  List<GpsPosition> _makeDemoRoute() {
    // Recorrido ilustrativo por Paseo de la Reforma, Ciudad de México.
    const coordinates = [
      [19.42208, -99.18081],
      [19.42261, -99.17936],
      [19.42308, -99.17793],
      [19.42359, -99.17648],
      [19.42408, -99.17506],
      [19.42459, -99.17361],
      [19.42509, -99.17217],
      [19.42559, -99.17072],
      [19.42609, -99.16929],
      [19.42659, -99.16785],
      [19.42709, -99.16642],
      [19.42759, -99.16498],
      [19.42809, -99.16354],
      [19.42860, -99.16210],
      [19.42910, -99.16066],
      [19.42960, -99.15922],
    ];
    final start = _now().toUtc().subtract(const Duration(minutes: 15));
    return List.generate(
      coordinates.length,
      (i) => GpsPosition(
        id: i + 1,
        latitude: coordinates[i][0],
        longitude: coordinates[i][1],
        recordedAt: start.add(Duration(minutes: i)),
        speedKmh: i == 15 ? 0 : 9.5 + (i % 4),
        altitudeM: 2240 + (i % 3).toDouble(),
        batteryPercent: 87 - i * 0.2,
        signalDbm: -79 - (i % 4).toDouble(),
        satellites: 11 + i % 3,
      ),
    );
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  void _cancelActiveRequest() {
    final abort = _activeAbort;
    if (abort != null && !abort.isCompleted) abort.complete();
  }

  @override
  void dispose() {
    _disposed = true;
    _generation++;
    _cancelActiveRequest();
    _timer?.cancel();
    if (_ownsClient) _client.close();
    super.dispose();
  }
}

Map<String, dynamic> _object(dynamic value) {
  if (value is! Map<String, dynamic>) {
    throw const FormatException('Se esperaba un objeto JSON.');
  }
  return value;
}

class _TrackerFailure implements Exception {
  const _TrackerFailure(this.message);
  final String message;
}
