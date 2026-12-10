import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:ruta_esp32/data/tracker_controller.dart';
import 'package:ruta_esp32/models/app_settings.dart';
import 'package:ruta_esp32/models/gps_position.dart';

void main() {
  group('Datos GPS', () {
    test('convierte zona horaria a UTC y conserva datos al serializar', () {
      final position = GpsPosition.fromJson(
        _point(1, time: '2026-10-16T10:00:00-06:00'),
      );
      expect(position.recordedAt, DateTime.utc(2026, 10, 16, 16));
      expect(position.recordedAt.isUtc, isTrue);
      expect(
        GpsPosition.fromJson(position.toJson()).toJson(),
        position.toJson(),
      );
    });

    test('rechaza coordenadas, fechas y telemetría inválidas', () {
      for (final patch in <Map<String, dynamic>>[
        {'latitude': 91},
        {'longitude': double.nan},
        {'speed_kmh': -1},
        {'latitude': '19.4'},
        {'battery_percent': 101},
        {'satellites': 1.5},
        {'recorded_at': '2026-02-30T10:00:00Z'},
        {'recorded_at': '2026-10-16T10:00:00'},
      ]) {
        expect(
          () => GpsPosition.fromJson({..._point(1), ...patch}),
          throwsFormatException,
        );
      }
    });

    test('haversine mide cruce del antimeridiano y suma tramos', () {
      GpsPosition point(int id, double longitude) => GpsPosition(
        id: id,
        latitude: 0,
        longitude: longitude,
        recordedAt: DateTime.utc(2026),
        speedKmh: 0,
      );
      final a = point(1, 179.9);
      final b = point(2, -179.9);
      expect(distanceMeters(a, b), closeTo(22239, 2));
      expect(distanceMeters(a, a), 0);
      expect(totalDistanceMeters([a, b, a]), closeTo(44478, 4));
      expect(totalDistanceMeters([]), 0);
    });
  });

  group('Configuración', () {
    test('serializa accesibilidad y permite borrar el centro de la zona', () {
      final settings = const AppSettings().copyWith(
        apiUrl: 'https://gps.example.com/',
        highContrast: true,
        largeText: true,
        geofenceLatitude: 19.4,
        geofenceLongitude: -99.1,
        geofenceEnabled: true,
      );
      final restored = AppSettings.fromJson(settings.toJson());
      expect(restored.apiUrl, 'https://gps.example.com');
      expect(restored.largeText, isTrue);
      final cleared = restored.copyWith(
        geofenceEnabled: false,
        geofenceLatitude: null,
        geofenceLongitude: null,
      );
      expect(AppSettings.fromJson(cleared.toJson()).geofenceLatitude, isNull);
    });

    test(
      'no admite URL con token, valores no finitos ni zonas incompletas',
      () {
        for (final patch in <Map<String, dynamic>>[
          {'apiUrl': 'https://server.test?token=secret'},
          {'apiUrl': 'https://user:secret@server.test'},
          {'pollSeconds': 0},
          {'theme': 'invalid'},
          {'geofenceRadiusM': double.infinity},
          {'geofenceLatitude': 19.4},
          {'geofenceEnabled': true},
        ]) {
          expect(() => AppSettings.fromJson(patch), throwsFormatException);
        }
      },
    );
  });

  group('Sincronización', () {
    test('una restauración tardía de caché no pisa la consulta del ajuste más reciente', () async {
      final store = _ControlledStorage()
        ..token = 'same-token'
        ..holdFirstCache = true
        ..firstCacheValue = jsonEncode({
          'source': 'https://new.example.com\nesp32-001',
          'synced_at': '2026-10-16T16:00:00Z',
          'positions': [_point(7)],
        });
      var requests = 0;
      final controller = TrackerController(
        storage: store,
        enablePolling: false,
        client: MockClient((_) async {
          requests++;
          return _response('esp32-001', [_point(88)]);
        }),
      );
      addTearDown(controller.dispose);
      await controller.initialize();
      final connection = controller.updateSettings(
        controller.settings.copyWith(
          apiUrl: 'https://new.example.com',
          demoMode: false,
        ),
        token: 'same-token',
      );
      await _settle();
      expect(store.cacheReads, 1);
      await controller.updateSettings(
        controller.settings.copyWith(highContrast: true),
      );
      expect(controller.latest!.id, 88);
      store.firstCache.complete();
      await connection;
      expect(requests, 1);
      expect(controller.latest!.id, 88);
      expect(controller.isStale, isFalse);
    });

    test('un ajuste visual concurrente no omite la primera consulta de un origen nuevo', () async {
      final store = _ControlledStorage()..holdFirstSettings = true;
      var requests = 0;
      final controller = TrackerController(
        storage: store,
        enablePolling: false,
        client: MockClient((_) async {
          requests++;
          return _response('esp32-001', [_point(88)]);
        }),
      );
      addTearDown(controller.dispose);
      await controller.initialize();
      final connection = controller.updateSettings(
        controller.settings.copyWith(
          apiUrl: 'https://new.example.com',
          demoMode: false,
        ),
        token: 'new-token',
      );
      await _settle();
      final visual = controller.updateSettings(
        controller.settings.copyWith(highContrast: true),
      );
      store.firstSettings.complete();
      await Future.wait([connection, visual]);
      expect(requests, 1);
      expect(controller.latest!.id, 88);
      expect(controller.settings.highContrast, isTrue);
    });

    test(
      'serializa snapshots concurrentes y conserva el último token y radio',
      () async {
        final store = _ControlledStorage()..holdFirstSettings = true;
        final controller = TrackerController(
          storage: store,
          enablePolling: false,
        );
        addTearDown(controller.dispose);
        await controller.initialize();
        final first = controller.updateSettings(
          controller.settings.copyWith(geofenceRadiusM: 600),
          token: 'first-token',
        );
        await _settle();
        final second = controller.updateSettings(
          controller.settings.copyWith(geofenceRadiusM: 900),
          token: 'last-token',
        );
        await _settle();
        expect(store.settingsWrites, 1);
        expect(store.tokenWrites, ['first-token']);
        expect(controller.settings.geofenceRadiusM, 900);
        store.firstSettings.complete();
        await Future.wait([first, second]);
        expect(store.maximumConcurrentWrites, 1);
        expect(store.token, 'last-token');
        expect(jsonDecode(store.settings!)['geofenceRadiusM'], 900);
        expect(controller.readToken, 'last-token');
        expect(controller.positions, isNotEmpty);
      },
    );

    test('un token seguro fallido conserva el acceso anterior y puede reintentarse', () async {
      final store = _ControlledStorage()..token = 'previous-token';
      final controller = TrackerController(
        storage: store,
        enablePolling: false,
      );
      addTearDown(controller.dispose);
      await controller.initialize();
      final proposed = controller.settings.copyWith(alias: 'Nuevo nombre');
      store.failNextToken = true;
      await controller.updateSettings(proposed, token: 'retry-this-token');
      expect(controller.error, contains('No se pudo guardar'));
      expect(store.token, 'previous-token');
      expect(controller.readToken, 'previous-token');
      expect(controller.settings.alias, 'Mi rastreador');
      expect(store.cacheDeletes, 0);
      expect(controller.positions, isNotEmpty);
      await controller.updateSettings(proposed, token: 'retry-this-token');
      expect(store.token, 'retry-this-token');
      expect(controller.readToken, 'retry-this-token');
      expect(controller.settings.alias, 'Nuevo nombre');
      expect(jsonDecode(store.settings!)['alias'], 'Nuevo nombre');
      expect(controller.error, isNull);
    });

    test('si falla settings después del token, restaura ambos y permite guardar después', () async {
      final store = _ControlledStorage()..token = 'previous-token';
      final controller = TrackerController(
        storage: store,
        enablePolling: false,
      );
      addTearDown(controller.dispose);
      await controller.initialize();
      store.failNextSettings = true;
      final proposed = controller.settings.copyWith(alias: 'Propuesto');
      await controller.updateSettings(proposed, token: 'new-token');
      expect(controller.error, isNotNull);
      expect(store.token, 'previous-token');
      expect(controller.readToken, 'previous-token');
      expect(jsonDecode(store.settings!)['alias'], 'Mi rastreador');
      expect(store.cacheDeletes, 0);
      await controller.updateSettings(proposed, token: 'new-token');
      expect(store.token, 'new-token');
      expect(jsonDecode(store.settings!)['alias'], 'Propuesto');
    });

    test('demostración no usa red ni se guarda como GPS real', () async {
      final store = _MemoryStorage();
      var requests = 0;
      final controller = TrackerController(
        storage: store,
        enablePolling: false,
        client: MockClient((_) async {
          requests++;
          return http.Response('', 500);
        }),
      );
      addTearDown(controller.dispose);
      await controller.initialize();
      final initial = controller.positions.length;
      await controller.refresh();
      expect(controller.positions.length, initial + 1);
      expect(requests, 0);
      expect(store.caches, isEmpty);
      expect(controller.lastSyncedAt, isNull);
    });

    test(
      'autentica, ordena el historial y conserva caché al fallar la red',
      () async {
        final store = _MemoryStorage.real();
        var fail = false;
        final controller = TrackerController(
          storage: store,
          enablePolling: false,
          client: MockClient((request) async {
            expect(request.url.path, '/v1/devices/esp32-001/positions');
            expect(request.url.queryParameters['limit'], '1000');
            expect(request.headers['Authorization'], 'Bearer read-only-secret');
            if (fail) throw http.ClientException('offline');
            return _response('esp32-001', [
              _point(2, time: '2026-10-16T16:01:00Z'),
              _point(1),
            ]);
          }),
        );
        addTearDown(controller.dispose);
        await controller.initialize();
        expect(controller.positions.map((p) => p.id), [1, 2]);
        expect(controller.isStale, isFalse);
        expect(store.caches.length, 1);
        expect(store.caches.values.single, isNot(contains('read-only-secret')));
        fail = true;
        await controller.refresh();
        expect(controller.positions.map((p) => p.id), [1, 2]);
        expect(controller.isStale, isTrue);
        expect(controller.error, contains('conectar'));
      },
    );

    test('nunca presenta ubicaciones del dispositivo anterior', () async {
      final store = _MemoryStorage.real();
      final controller = TrackerController(
        storage: store,
        enablePolling: false,
        client: MockClient((request) async {
          if (request.url.path.contains('new-device')) {
            return http.Response('', 401);
          }
          return _response('esp32-001', [_point(1)]);
        }),
      );
      addTearDown(controller.dispose);
      await controller.initialize();
      expect(controller.positions, isNotEmpty);
      await controller.updateSettings(
        controller.settings.copyWith(deviceId: 'new-device'),
      );
      expect(controller.positions, isEmpty);
      expect(controller.lastSyncedAt, isNull);
      expect(controller.error, contains('Acceso denegado'));
    });

    test(
      'restaura solamente la caché de su origen y la marca como guardada',
      () async {
        final store = _MemoryStorage.real();
        store.caches['https://old.example.com\nesp32-001'] = jsonEncode({
          'source': 'https://old.example.com\nesp32-001',
          'synced_at': '2026-10-16T16:00:00Z',
          'positions': [_point(7)],
        });
        store.caches['https://other.example.com\nesp32-001'] = jsonEncode({
          'source': 'https://other.example.com\nesp32-001',
          'synced_at': '2026-10-16T16:00:00Z',
          'positions': [_point(99)],
        });
        final controller = TrackerController(
          storage: store,
          enablePolling: false,
          client: MockClient(
            (_) async => throw http.ClientException('offline'),
          ),
        );
        addTearDown(controller.dispose);
        await controller.initialize();
        expect(controller.latest!.id, 7);
        expect(controller.isStale, isTrue);
        expect(controller.lastSyncedAt, DateTime.utc(2026, 10, 16, 16));
      },
    );

    test(
      'explica un timeout sin filtrar excepciones de red al usuario',
      () async {
        final response = Completer<http.Response>();
        final controller = TrackerController(
          storage: _MemoryStorage.real(),
          enablePolling: false,
          requestTimeout: const Duration(milliseconds: 5),
          client: MockClient((_) => response.future),
        );
        addTearDown(controller.dispose);
        await controller.initialize();
        expect(controller.error, contains('tardó demasiado'));
        expect(controller.isLoading, isFalse);
        response.complete(_response('esp32-001', [_point(1)]));
      },
    );

    test(
      'descarta respuesta obsoleta y no solapa HTTP al cambiar de origen',
      () async {
        final oldResponse = Completer<http.Response>();
        var inFlight = 0;
        var maximumInFlight = 0;
        final store = _MemoryStorage.real();
        final controller = TrackerController(
          storage: store,
          enablePolling: false,
          client: MockClient((request) async {
            inFlight++;
            if (inFlight > maximumInFlight) maximumInFlight = inFlight;
            try {
              if (request.url.host == 'old.example.com') {
                return await oldResponse.future;
              }
              return _response('esp32-001', [_point(22)]);
            } finally {
              inFlight--;
            }
          }),
        );
        addTearDown(controller.dispose);
        final initialized = controller.initialize();
        await _settle();
        expect(inFlight, 1);
        final changed = controller.updateSettings(
          controller.settings.copyWith(apiUrl: 'https://new.example.com'),
        );
        await _settle();
        expect(controller.positions, isEmpty);
        oldResponse.complete(_response('esp32-001', [_point(11)]));
        await Future.wait([initialized, changed]);
        expect(maximumInFlight, 1);
        expect(controller.latest!.id, 22);
        expect(store.caches.keys.single, startsWith('https://new.example.com'));
      },
    );

    test(
      'JSON inválido preserva datos y background no inicia consultas',
      () async {
        final store = _MemoryStorage.real();
        var count = 0;
        var malformed = false;
        final controller = TrackerController(
          storage: store,
          enablePolling: false,
          client: MockClient((_) async {
            count++;
            return malformed
                ? http.Response('{', 200)
                : _response('esp32-001', [_point(1)]);
          }),
        );
        addTearDown(controller.dispose);
        await controller.initialize();
        malformed = true;
        await controller.refresh();
        expect(controller.latest!.id, 1);
        expect(controller.error, contains('inválidos'));
        controller.setForeground(false);
        await controller.updateSettings(
          controller.settings.copyWith(deviceId: 'new-device'),
        );
        expect(count, 2);
        expect(controller.positions, isEmpty);
      },
    );
  });
}

Map<String, dynamic> _point(int id, {String time = '2026-10-16T16:00:00Z'}) => {
  'id': id,
  'latitude': 19.426,
  'longitude': -99.167,
  'recorded_at': time,
  'speed_kmh': 12.5,
  'battery_percent': 80,
  'altitude_m': 2240,
  'signal_dbm': -78,
  'satellites': 12,
};

http.Response _response(String device, List<Map<String, dynamic>> positions) =>
    http.Response(
      jsonEncode({'device_id': device, 'positions': positions}),
      200,
      headers: {'content-type': 'application/json; charset=utf-8'},
    );

Future<void> _settle() async {
  for (var i = 0; i < 8; i++) {
    await Future<void>.delayed(Duration.zero);
  }
}

class _MemoryStorage implements TrackerStorage {
  _MemoryStorage();
  _MemoryStorage.real()
    : settings = jsonEncode(
        const AppSettings(
          apiUrl: 'https://old.example.com',
          demoMode: false,
        ).toJson(),
      ),
      token = 'read-only-secret';

  String? settings;
  String? token;
  final Map<String, String> caches = {};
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
  Future<String?> readCache(String source) async => caches[source];
  @override
  Future<void> writeCache(String source, String value) async {
    caches[source] = value;
  }

  @override
  Future<void> deleteCache(String source) async {
    caches.remove(source);
  }
}

class _ControlledStorage extends _MemoryStorage {
  bool holdFirstSettings = false;
  bool failNextToken = false;
  bool failNextSettings = false;
  final firstSettings = Completer<void>();
  bool holdFirstCache = false;
  final firstCache = Completer<void>();
  String? firstCacheValue;
  int cacheReads = 0;
  int settingsWrites = 0;
  int cacheDeletes = 0;
  int _concurrentWrites = 0;
  int maximumConcurrentWrites = 0;
  final List<String> tokenWrites = [];

  @override
  Future<String?> readCache(String source) async {
    cacheReads++;
    if (holdFirstCache && cacheReads == 1) {
      await firstCache.future;
      return firstCacheValue;
    }
    return super.readCache(source);
  }

  void _started() {
    _concurrentWrites++;
    if (_concurrentWrites > maximumConcurrentWrites) {
      maximumConcurrentWrites = _concurrentWrites;
    }
  }

  @override
  Future<void> writeSettings(String value) async {
    _started();
    settingsWrites++;
    try {
      if (holdFirstSettings && settingsWrites == 1) await firstSettings.future;
      if (failNextSettings) {
        failNextSettings = false;
        throw StateError('settings storage unavailable');
      }
      await super.writeSettings(value);
    } finally {
      _concurrentWrites--;
    }
  }

  @override
  Future<void> writeToken(String value) async {
    _started();
    tokenWrites.add(value);
    try {
      if (failNextToken) {
        failNextToken = false;
        throw StateError('secure storage unavailable');
      }
      await super.writeToken(value);
    } finally {
      _concurrentWrites--;
    }
  }

  @override
  Future<void> deleteCache(String source) async {
    cacheDeletes++;
    await super.deleteCache(source);
  }
}
