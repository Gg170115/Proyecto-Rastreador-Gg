import 'package:flutter_test/flutter_test.dart';
import 'package:ruta_esp32/ui/pairing_scanner_page.dart';

void main() {
  const example = 'Abcde1234567890_f-GhiJKLMNOPQrs';
  test('scanned code preserves the original secret exactly', () {
    expect(parseTrackerPairingQr('rastro-pair:$example'), example);
    final max = List.filled(128, 'Z').join();
    expect(parseTrackerPairingQr('rastro-pair:$max'), max);
  });

  test(
    'does not accept ordinary URLs, tokens, whitespace or oversized codes',
    () {
      final oversized = List.filled(129, 'Z').join();
      for (final invalid in <String?>[
        null,
        example,
        'https://example.test/rastro-pair:$example',
        'rastro-pair:https://example.test',
        'rastro-pair:$example\n',
        'rastro-pair: $example',
        'rastro-pair:12345',
        'rastro-pair:$oversized',
      ]) {
        expect(parseTrackerPairingQr(invalid), isNull);
      }
    },
  );
}
