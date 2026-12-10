import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/testing.dart';
import 'package:ruta_esp32/main.dart';

import 'cloud_sync_test.dart' show Memory;
import 'login_test.dart' show controller;

void main() {
  testWidgets('Login is clean and demonstration stays explicit', (
    tester,
  ) async {
    final c = controller(
      Memory(),
      MockClient((_) async => fail('The demo must not use the network.')),
    );
    await tester.pumpWidget(RastroApp(controller: c));
    await tester.pumpAndSettle();
    expect(find.text('Rastreador Gg'), findsOneWidget);
    expect(find.text('Datos de ejemplo'), findsNothing);
    expect(find.text('Mi rastreador'), findsNothing);
    expect(c.positions, isEmpty);
    final demo = find.byTooltip('Ver demostración');
    await tester.ensureVisible(demo);
    await tester.tap(demo);
    await tester.pumpAndSettle();
    expect(c.positions, isNotEmpty);
    expect(find.text('Satélites'), findsOneWidget);
    await tester.tap(find.text('Salir de la demostración'));
    await tester.pumpAndSettle();
    expect(c.requiresLogin, isTrue);
    expect(c.positions, isEmpty);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
    'Registration masks an earlier reveal and advances the keyboard',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(320, 540);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final c = controller(
        Memory(),
        MockClient((_) async => fail('Editing must not authenticate.')),
      );
      await tester.pumpWidget(RastroApp(controller: c));
      await tester.pumpAndSettle();
      final field = find.widgetWithText(TextFormField, 'Contraseña');
      EditableText input(Finder formField) => tester.widget<EditableText>(
        find.descendant(of: formField, matching: find.byType(EditableText)),
      );
      final visible = find.byTooltip('Mostrar contraseña');
      await tester.ensureVisible(visible);
      await tester.tap(visible);
      await tester.pumpAndSettle();
      expect(input(field).obscureText, isFalse);

      final create = find.text('Crear cuenta');
      await tester.ensureVisible(create);
      await tester.tap(create);
      await tester.pumpAndSettle();
      expect(input(field).obscureText, isTrue);
      expect(input(field).textInputAction, TextInputAction.next);
      final confirm = find.widgetWithText(
        TextFormField,
        'Repite la contraseña',
      );
      final code = find.widgetWithText(TextFormField, 'Código de vinculación');
      await tester.enterText(field, 'Once-Letras');
      await tester.pumpAndSettle();
      expect(find.text('Tienes 11; usa de 12 a 128'), findsOneWidget);
      await tester.enterText(field, 'Once-Letras%');
      await tester.pumpAndSettle();
      expect(find.text('Tienes 11; usa de 12 a 128'), findsNothing);
      await tester.testTextInput.receiveAction(TextInputAction.next);
      await tester.pumpAndSettle();
      expect(input(confirm).focusNode.hasFocus, isTrue);
      await tester.testTextInput.receiveAction(TextInputAction.next);
      await tester.pumpAndSettle();
      expect(input(code).focusNode.hasFocus, isTrue);
      expect(c.requiresLogin, isTrue);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );
}
