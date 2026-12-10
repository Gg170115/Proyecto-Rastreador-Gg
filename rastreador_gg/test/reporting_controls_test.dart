import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:ruta_esp32/main.dart';

import 'cloud_sync_test.dart' show Memory;
import 'login_test.dart' show controller, loggedIn, points, session;
import 'widget_test.dart' show selectTab;

void main() {
  testWidgets(
    'modes are independent and pending automatically becomes applied',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(390, 844));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      var saved = <String, dynamic>{
        'seconds': 120,
        'stationary': false,
        'on_change': false,
        'performance': false,
        'led': false,
      };
      final sent = <Map<String, dynamic>>[];
      var confirmed = true;
      var reads = 0;
      int? traffic;
      int? requests;
      var online = false;
      final c = controller(
        Memory(),
        MockClient((request) async {
          if (request.url.path.endsWith('/login')) return loggedIn();
          if (!request.url.path.endsWith('/reporting')) return points();
          expect(request.headers['authorization'], 'Bearer $session');
          if (request.method == 'POST') {
            saved = jsonDecode(request.body) as Map<String, dynamic>;
            sent.add(saved);
            confirmed = false;
          } else {
            reads++;
          }
          return http.Response(
            jsonEncode({
              ...saved,
              'applied_seconds': confirmed ? saved['seconds'] : 120,
              'confirmed': confirmed,
              'device_online': online,
              'traffic_bytes': traffic,
              'traffic_requests': requests,
            }),
            200,
          );
        }),
      );
      await c.initialize();
      await c.signIn('prototipo', 'example-test-only');
      await tester.pumpWidget(RastroApp(controller: c));
      await tester.pumpAndSettle();
      await selectTab(tester, 'Ajustes');
      expect(find.text('Aplicado en el rastreador'), findsOneWidget);
      expect(find.text('Aún no hay medición de datos'), findsOneWidget);
      expect(find.text('Aún no hay conteo de peticiones'), findsOneWidget);
      final performance = find.widgetWithText(SwitchListTile, 'Rendimiento');
      final led = find.widgetWithText(SwitchListTile, 'Luz de la placa');
      expect(tester.widget<SwitchListTile>(performance).value, isFalse);
      expect(tester.widget<SwitchListTile>(led).value, isFalse);
      await tester.ensureVisible(performance);
      await tester.tap(performance);
      await tester.pumpAndSettle();
      expect(tester.widget<SwitchListTile>(led).value, isFalse);
      await tester.ensureVisible(led);
      await tester.tap(led);
      await tester.pumpAndSettle();

      final periodic = find.widgetWithText(
        SwitchListTile,
        'Enviar aunque esté quieto',
      );
      final changed = find.widgetWithText(
        SwitchListTile,
        'Enviar cuando cambie la posición',
      );
      await tester.ensureVisible(periodic);
      await tester.tap(periodic);
      await tester.pumpAndSettle();
      expect(tester.widget<SwitchListTile>(periodic).value, isTrue);
      expect(tester.widget<SwitchListTile>(changed).value, isFalse);
      await tester.ensureVisible(changed);
      await tester.tap(changed);
      await tester.pumpAndSettle();
      final fast = find.widgetWithText(ChoiceChip, '30 s');
      await tester.ensureVisible(fast);
      await tester.tap(fast);
      await tester.pumpAndSettle();
      final save = find.text('Guardar cambios');
      await tester.ensureVisible(save);
      await tester.tap(save);
      await tester.pumpAndSettle();
      expect(sent.single, {
        'seconds': 30,
        'stationary': true,
        'on_change': true,
        'performance': true,
        'led': true,
      });
      expect(find.textContaining('vuelva a conectarse'), findsOneWidget);
      online = true;
      await tester.pump(const Duration(seconds: 5));
      await tester.pumpAndSettle();
      expect(find.textContaining('Esperando confirmación'), findsOneWidget);
      final before = reads;
      confirmed = true;
      await tester.pump(const Duration(seconds: 5));
      await tester.pumpAndSettle();
      expect(reads, greaterThan(before));
      expect(find.text('Aplicado en el rastreador'), findsOneWidget);
      expect(find.text('Sincronizando…'), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );
}
