import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:ruta_esp32/data/tracker_controller.dart';
import 'package:ruta_esp32/config/prototype.dart';
import 'package:ruta_esp32/models/app_settings.dart';
import 'package:ruta_esp32/main.dart';
import 'package:flutter/material.dart';

import 'cloud_sync_test.dart' show Memory;

final session = 'sess_${List.filled(64, 'a').join()}';
http.Response loggedIn() => http.Response(
  jsonEncode({
    'token': session,
    'username': 'prototipo',
    'device_id': 'esp32-001',
    'expires_at': '2099-01-01T00:00:00Z',
  }),
  200,
);
http.Response points() => http.Response(
  jsonEncode({
    'device_id': 'esp32-001',
    'positions': [],
    'sync': {
      'epoch': List.filled(32, 'b').join(),
      'cursor': 0,
      'mode': 'snapshot',
      'has_more': false,
      'retained_since': '2026-01-01T00:00:00Z',
    },
  }),
  200,
);
TrackerController controller(Memory store, http.Client client) =>
    TrackerController(
      storage: store,
      client: client,
      requireLogin: true,
      enablePolling: false,
      loginUrl: 'https://gps.example.com',
    );

class FailingTokenDeletion extends Memory {
  @override
  Future<void> writeToken(String value) async {
    if (value.isEmpty) throw StateError('Synthetic storage failure');
    await super.writeToken(value);
  }
}

void main() {
  test(
    'logout immediately hides the session while remote logout is pending',
    () async {
      final store = Memory();
      final remote = Completer<http.Response>();
      final c = controller(
        store,
        MockClient((r) async {
          if (r.url.path.endsWith('/login')) return loggedIn();
          if (r.url.path.endsWith('/logout')) return remote.future;
          return points();
        }),
      );
      addTearDown(c.dispose);
      await c.initialize();
      await c.signIn('prototipo', 'test-only');
      final logout = c.signOut();
      expect(c.requiresLogin, isTrue);
      expect(c.positions, isEmpty);
      expect(c.readToken, isEmpty);
      // Another login need not wait for old network revocation.
      await c.signIn('prototipo', 'test-only');
      remote.complete(http.Response('', 204));
      await logout;
      expect(c.requiresLogin, isFalse);
      expect(store.token, session);
    },
  );

  test(
    'failed secure storage deletion does not restore signed-out access',
    () async {
      final store = FailingTokenDeletion();
      var requests = 0;
      final c = controller(
        store,
        MockClient((r) async {
          requests++;
          if (r.url.path.endsWith('/login')) return loggedIn();
          if (r.url.path.endsWith('/logout')) {
            throw http.ClientException('Offline');
          }
          return points();
        }),
      );
      addTearDown(c.dispose);
      await c.initialize();
      await c.signIn('prototipo', 'test-only');
      await c.signOut();
      expect(c.requiresLogin, isTrue);
      expect(c.readToken, isEmpty);
      expect(store.token, session); // Secure deletion failed.
      expect(jsonDecode(store.settings!)['accountUsername'], isEmpty);
      final before = requests;
      final reopened = controller(
        store,
        MockClient((r) async {
          requests++;
          return points();
        }),
      );
      addTearDown(reopened.dispose);
      await reopened.initialize();
      expect(reopened.requiresLogin, isTrue);
      expect(reopened.positions, isEmpty);
      expect(requests, before);
    },
  );

  test(
    'registration sends pairing code once and saves only a scoped session',
    () async {
      final store = Memory();
      final c = controller(
        store,
        MockClient((r) async {
          if (r.url.path.endsWith('/register')) {
            expect(r.followRedirects, isFalse);
            expect(jsonDecode(r.body), {
              'username': 'owner',
              'password': 'secret-password-123',
              'pairing_code': 'private-device-code',
            });
            return loggedIn();
          }
          return points();
        }),
      );
      addTearDown(c.dispose);
      await c.initialize();
      await c.register(
        ' Owner ',
        'secret-password-123',
        ' private-device-code ',
      );
      expect(c.requiresLogin, isFalse);
      expect(store.token, session);
      expect(store.settings, isNot(contains('secret-password-123')));
      expect(store.settings, isNot(contains('private-device-code')));
    },
  );

  test(
    'failed pairing or duplicate account never creates local access',
    () async {
      for (final status in [400, 403, 409, 503]) {
        final store = Memory();
        final c = controller(
          store,
          MockClient((r) async => http.Response('{}', status)),
        );
        await c.initialize();
        final originalToken = store.token;
        await expectLater(
          c.register('owner', 'secret-password-123', 'bad'),
          throwsFormatException,
        );
        expect(c.requiresLogin, isTrue);
        expect(store.token, originalToken);
        c.dispose();
      }
    },
  );

  testWidgets('registration validates matching passwords and pairing code', (
    tester,
  ) async {
    final c = controller(
      Memory(),
      MockClient((r) async => http.Response('{}', 403)),
    );
    await tester.pumpWidget(RastroApp(controller: c));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Crear cuenta'));
    await tester.pumpAndSettle();
    expect(find.text('Código de vinculación'), findsOneWidget);
    await tester.ensureVisible(find.text('Crear cuenta y conectar'));
    await tester.tap(find.text('Crear cuenta y conectar'));
    await tester.pumpAndSettle();
    expect(find.text('Escribe el código del rastreador'), findsOneWidget);
    expect(c.requiresLogin, isTrue);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });
  test(
    'build without dart defines still logs in to the public prototype server',
    () async {
      expect(prototypeLoginEnabled, isTrue);
      expect(prototypeApiUrl, defaultPrototypeApiUrl);
      expect(const AppSettings().apiUrl, defaultPrototypeApiUrl);
      final c = TrackerController(
        storage: Memory(),
        enablePolling: false,
        requireLogin: prototypeLoginEnabled,
        client: MockClient((r) async {
          expect(r.url.origin, defaultPrototypeApiUrl);
          return r.url.path.endsWith('/login') ? loggedIn() : points();
        }),
      );
      addTearDown(c.dispose);
      await c.initialize();
      expect(c.requiresLogin, isTrue);
      await c.signIn('prototipo', 'test-only');
      expect(c.requiresLogin, isFalse);
      expect(c.settings.demoMode, isFalse);
    },
  );
  test('credentials become a saved session; reopen needs no password; logout revokes', () async {
    final store = Memory();
    final paths = <String>[];
    final client = MockClient((r) async {
      paths.add(r.url.path);
      expect(r.followRedirects, isFalse);
      if (r.url.path.endsWith('/login')) {
        expect(jsonDecode(r.body), {
          'username': 'prototipo',
          'password': 'secret-test',
        });
        return loggedIn();
      }
      expect(r.headers['Authorization'], 'Bearer $session');
      return r.url.path.endsWith('/logout') ? http.Response('', 204) : points();
    });
    final first = controller(store, client);
    await first.initialize();
    expect(first.requiresLogin, isTrue);
    expect(
      paths,
      isEmpty,
    ); // No legacy-token or cached GPS requests before login.
    await first.signIn(' Prototipo ', 'secret-test');
    expect(first.requiresLogin, isFalse);
    expect(store.token, session);
    expect(store.settings, isNot(contains('secret-test')));
    first.dispose();
    final reopened = controller(store, client);
    addTearDown(reopened.dispose);
    await reopened.initialize();
    expect(reopened.requiresLogin, isFalse);
    expect(paths.where((p) => p.endsWith('/login')).length, 1);
    await reopened.signOut();
    expect(reopened.requiresLogin, isTrue);
    expect(store.token, '');
    expect(reopened.positions, isEmpty);
    expect(paths.last, endsWith('/logout'));
  });
  test('wrong credentials do not replace settings; expired session returns to login', () async {
    final store = Memory();
    var accept = false;
    final c = controller(
      store,
      MockClient((r) async {
        if (r.url.path.endsWith('/login')) {
          return accept ? loggedIn() : http.Response('{}', 401);
        }
        return http.Response('{}', 401);
      }),
    );
    addTearDown(c.dispose);
    await c.initialize();
    final original = store.settings;
    await expectLater(c.signIn('prototipo', 'wrong'), throwsFormatException);
    expect(store.settings, original);
    accept = true;
    // The first fetch immediately reports expiration and clears the session.
    await expectLater(c.signIn('prototipo', 'correct'), throwsFormatException);
    expect(c.requiresLogin, isTrue);
    expect(store.token, '');
  });
  testWidgets(
    'APK login displays only user and password, technical settings collapsed',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(390, 844));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final c = controller(
        Memory(),
        MockClient((r) async => http.Response('{}', 401)),
      );
      await tester.pumpWidget(RastroApp(controller: c));
      await tester.pumpAndSettle();
      expect(find.text('Usuario'), findsOneWidget);
      expect(find.text('Contraseña'), findsOneWidget);
      expect(find.text('Token de consulta'), findsNothing);
      await tester.tap(find.text('Entrar'));
      await tester.pumpAndSettle();
      expect(find.text('Escribe tu usuario'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );
}
