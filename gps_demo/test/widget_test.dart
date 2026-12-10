import 'package:flutter_test/flutter_test.dart';
import 'package:gps_demo/main.dart';

void main() {
  testWidgets('muestra una pantalla sin lecturas al arrancar', (tester) async {
    await tester.pumpWidget(const GpsApp());
    expect(find.text('GPS en vivo'), findsOneWidget);
    expect(find.text('Sin seguimiento'), findsOneWidget);
    expect(find.text('Iniciar ubicación'), findsOneWidget);
    expect(find.text('—'), findsNWidgets(4));
  });
}
