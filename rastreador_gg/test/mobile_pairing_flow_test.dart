import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/testing.dart';
import 'package:mobile_scanner/mobile_scanner.dart';
import 'package:ruta_esp32/main.dart';

import 'cloud_sync_test.dart' show Memory;
import 'login_test.dart' show controller;

class FakeCamera extends MobileScannerPlatform {
  final scans = StreamController<BarcodeCapture?>.broadcast();
  var starts = 0;

  @override
  Stream<BarcodeCapture?> get barcodesStream => scans.stream;
  @override
  Stream<TorchState> get torchStateStream => const Stream.empty();
  @override
  Stream<double> get zoomScaleStateStream => const Stream.empty();
  @override
  Widget buildCameraView() => const SizedBox.expand();
  @override
  Future<MobileScannerViewAttributes> start(StartOptions options) async {
    starts++;
    return const MobileScannerViewAttributes(
      cameraDirection: CameraFacing.back,
      currentTorchMode: TorchState.off,
      size: Size(640, 480),
    );
  }

  @override
  Future<void> stop() async {}
  @override
  Future<void> dispose() async {}

  void capture(String code) => scans.add(
    BarcodeCapture(
      barcodes: [Barcode(format: BarcodeFormat.qrCode, rawValue: code)],
    ),
  );
}

void main() {
  testWidgets('QR fills the masked registration field without submitting', (
    tester,
  ) async {
    final original = MobileScannerPlatform.instance;
    final camera = FakeCamera();
    MobileScannerPlatform.instance = camera;
    addTearDown(() async {
      MobileScannerPlatform.instance = original;
      await camera.scans.close();
    });

    final c = controller(
      Memory(),
      MockClient((request) async {
        fail('Scanning alone must not contact the server.');
      }),
    );
    await tester.pumpWidget(RastroApp(controller: c));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Crear cuenta'));
    await tester.pumpAndSettle();
    expect(camera.starts, 0);
    final help = find.byTooltip('¿Dónde está el código?');
    await tester.ensureVisible(help);
    await tester.tap(help);
    await tester.pumpAndSettle();
    expect(find.textContaining('Dispositivo → Vinculación'), findsOneWidget);
    await tester.tap(find.text('Entendido'));
    await tester.pumpAndSettle();
    final scan = find.text('Escanear QR');
    await tester.ensureVisible(scan);
    await tester.tap(scan);
    await tester.pumpAndSettle();
    expect(camera.starts, 1);

    camera.capture('https://example.test/not-a-pairing-qr');
    await tester.pumpAndSettle();
    expect(
      find.textContaining('Ese QR no es de Rastreador Gg'),
      findsOneWidget,
    );
    const code = 'test-abcde_1234567890_fghi';
    camera.capture('rastro-pair:$code');
    await tester.pumpAndSettle();

    final field = tester.widget<EditableText>(
      find.descendant(
        of: find.widgetWithText(TextFormField, 'Código de vinculación'),
        matching: find.byType(EditableText),
      ),
    );
    expect(field.controller.text, code);
    expect(field.obscureText, isTrue);
    expect(c.requiresLogin, isTrue);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
