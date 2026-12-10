import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/testing.dart';

import 'cloud_sync_test.dart' as cloud;

import 'package:ruta_esp32/data/tracker_controller.dart';
import 'package:ruta_esp32/main.dart';
import 'package:ruta_esp32/models/app_settings.dart';
import 'package:shared_preferences/shared_preferences.dart';

class MemoryStorage implements TrackerStorage {
  MemoryStorage({AppSettings settings = const AppSettings()})
    : saved = jsonEncode(settings.toJson());
  String? saved;
  @override
  Future<String?> readSettings() async => saved;
  @override
  Future<void> writeSettings(String value) async {
    saved = value;
  }

  @override
  Future<String?> readToken() async => null;
  @override
  Future<void> writeToken(String value) async {}
  @override
  Future<String?> readCache(String source) async => null;
  @override
  Future<void> writeCache(String source, String value) async {}
  @override
  Future<void> deleteCache(String source) async {}
}

Future<void> selectTab(WidgetTester tester, String name) async {
  await tester.tap(
    find.descendant(of: find.byType(NavigationBar), matching: find.text(name)),
  );
  await tester.pumpAndSettle();
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));
  testWidgets('Ruta acompañada prueba estados y guarda una referencia local', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(390, 844));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final c = TrackerController(storage: MemoryStorage(), enablePolling: false);
    await tester.pumpWidget(RastroApp(controller: c));
    await tester.pumpAndSettle();
    expect(find.text('Rastreador Gg'), findsOneWidget);
    expect(find.text('Tu camino, siempre cerca.'), findsNothing);
    await tester.tap(find.byTooltip('Ruta acompañada'));
    await tester.pumpAndSettle();
    for (final scenario in [
      ('Desvío', 'Desvío detectado'),
      ('Parada', 'Parada detectada'),
      ('Sin lecturas', 'Sin lecturas recientes'),
      ('En ruta', 'Dentro de la ruta'),
    ]) {
      await tester.ensureVisible(
        find.widgetWithText(OutlinedButton, scenario.$1),
      );
      await tester.tap(find.widgetWithText(OutlinedButton, scenario.$1));
      await tester.pumpAndSettle();
      expect(find.text(scenario.$2), findsOneWidget);
      expect(find.textContaining('Prueba de ejemplo.'), findsOneWidget);
    }
    final save = find.text('Usar recorrido del mapa');
    await tester.ensureVisible(save);
    await tester.pumpAndSettle();
    await tester.tap(save);
    await tester.pumpAndSettle();
    final prefs = await SharedPreferences.getInstance();
    expect(
      prefs.getKeys().any((key) => key.startsWith('gg.journey.v1.')),
      isTrue,
    );
    expect(find.textContaining('Prueba de ejemplo.'), findsNothing);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });
  testWidgets(
    'muestra mapa sin banner y conserva el origen de los datos en dispositivo',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(390, 844));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final c = TrackerController(
        storage: MemoryStorage(),
        enablePolling: false,
      );
      await tester.pumpWidget(RastroApp(controller: c));
      await tester.pumpAndSettle();
      expect(find.text('Modo demostración'), findsNothing);
      expect(find.text('RECORRIDO DE EJEMPLO'), findsNothing);
      expect(find.textContaining('sin placa conectada'), findsNothing);
      expect(c.positions, isNotEmpty);
      await selectTab(tester, 'Historial');
      expect(find.text('Copiar historial'), findsOneWidget);
      await selectTab(tester, 'Dispositivo');
      expect(find.text('LILYGO T-SIM7670G-S3'), findsNothing);
      expect(find.text('Demostración'), findsOneWidget);
      expect(find.text('Mi rastreador'), findsNothing);
      await tester.tap(find.text('Ver batería'));
      await tester.pumpAndSettle();
      expect(find.text('Ver dispositivo'), findsOneWidget);
      await selectTab(tester, 'Ajustes');
      expect(find.text('Apariencia'), findsOneWidget);
      expect(find.text('Contraste alto'), findsNothing);
      await tester.ensureVisible(find.text('Conexión avanzada'));
      await tester.tap(find.text('Conexión avanzada'));
      await tester.pumpAndSettle();
      expect(find.text('Conecta tu rastreador'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'muestra batería y señal recibidas, y distingue una lectura ausente',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(390, 844));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final now = DateTime.now().toUtc().subtract(const Duration(minutes: 20));
      var calls = 0;
      final c = TrackerController(
        storage: cloud.Memory(),
        enablePolling: false,
        client: MockClient((r) async {
          final i = ++calls;
          return cloud.response(
            [
              {
                ...cloud.point(i),
                'recorded_at': now.add(Duration(seconds: i)).toIso8601String(),
                'battery_percent': i == 1 ? 0 : null,
                'signal_dbm': i == 1 ? -96 : null,
              },
            ],
            i,
            delta: i > 1,
          );
        }),
      );
      await tester.pumpWidget(RastroApp(controller: c));
      await tester.pumpAndSettle();
      expect(find.text('0 %'), findsOneWidget);
      expect(find.text('-96 dBm'), findsOneWidget);
      expect(find.text('0.000000, 0.000000'), findsOneWidget);
      expect(find.text('Última ubicación conocida'), findsNothing);
      await selectTab(tester, 'Mapa');
      expect(find.text('Sin datos recientes'), findsNothing);
      expect(find.text('Última ubicación conocida'), findsNothing);
      await selectTab(tester, 'Dispositivo');
      expect(find.text('-96 dBm'), findsOneWidget);
      await tester.tap(find.text('Ver batería'));
      await tester.pumpAndSettle();
      expect(find.text('0 %'), findsOneWidget);
      expect(find.textContaining('Última estimación:'), findsOneWidget);
      await tester.tap(find.byTooltip('Actualizar ubicación'));
      await tester.pumpAndSettle();
      expect(find.text('Nivel no disponible'), findsNothing);
      expect(find.text('0 %'), findsOneWidget);
      expect(find.textContaining('Última estimación:'), findsOneWidget);
      expect(find.textContaining('es de la última medición'), findsOneWidget);
      await selectTab(tester, 'Dispositivo');
      expect(find.text('Sin medición'), findsOneWidget);
      expect(find.textContaining('0 % ·'), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'pantalla estrecha con texto grande y contraste admite las vistas principales',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(320, 700));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final c = TrackerController(
        storage: MemoryStorage(
          settings: const AppSettings(
            largeText: true,
            highContrast: true,
            theme: 'dark',
            reduceMotion: true,
          ),
        ),
        enablePolling: false,
      );
      await tester.pumpWidget(RastroApp(controller: c));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      for (final name in [
        'Resumen',
        'Historial',
        'Dispositivo',
        'Ajustes',
        'Mapa',
      ]) {
        await selectTab(tester, name);
        expect(
          tester.takeException(),
          isNull,
          reason: 'Vista $name sin desbordamientos',
        );
        if (name == 'Mapa') {
          expect(
            find.textContaining('no calcula una ruta por calles'),
            findsNothing,
          );
          expect(find.textContaining('muestras en este período'), findsNothing);
          expect(find.text('© OpenStreetMap contributors'), findsOneWidget);
        }
      }
      await tester.tap(find.byTooltip('Chat'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(ActionChip, 'Batería'));
      await tester.pumpAndSettle();
      expect(find.text('Tú'), findsOneWidget);
      expect(find.textContaining('Datos de ejemplo.'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.tap(find.byType(BackButton));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Ruta acompañada'));
      await tester.pumpAndSettle();
      expect(find.text('Ruta acompañada'), findsOneWidget);
      expect(
        tester.takeException(),
        isNull,
        reason: 'Ruta acompañada con texto grande',
      );
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );
}
