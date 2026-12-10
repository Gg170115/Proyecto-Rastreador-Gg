import 'package:flutter/material.dart';
import 'package:mobile_scanner/mobile_scanner.dart';

/// Accept only our QR envelope, never a URL, credential, or arbitrary text.
String? parseTrackerPairingQr(String? raw) {
  const prefix = 'rastro-pair:';
  if (raw == null || !raw.startsWith(prefix)) return null;
  final code = raw.substring(prefix.length);
  if (code.length < 20 ||
      code.length > 128 ||
      RegExp(r'[^A-Za-z0-9_-]').hasMatch(code)) {
    return null;
  }
  return code;
}

class PairingScannerPage extends StatefulWidget {
  const PairingScannerPage({super.key});

  @override
  State<PairingScannerPage> createState() => _PairingScannerPageState();
}

class _PairingScannerPageState extends State<PairingScannerPage> {
  bool _accepted = false;
  bool _wrongCode = false;

  void _detect(BarcodeCapture capture) {
    if (_accepted || !mounted || ModalRoute.of(context)?.isCurrent != true) {
      return;
    }
    for (final barcode in capture.barcodes) {
      if (barcode.format != BarcodeFormat.qrCode) continue;
      final code = parseTrackerPairingQr(barcode.rawValue);
      if (code != null) {
        _accepted = true;
        Navigator.of(context).pop(code);
        return;
      }
    }
    if (capture.barcodes.isNotEmpty && !_wrongCode) {
      setState(() => _wrongCode = true);
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Escanear QR')),
    body: SafeArea(
      child: Column(
        children: [
          Expanded(
            child: MobileScanner(
              onDetect: _detect,
              errorBuilder: (context, error) => Center(
                child: Padding(
                  padding: const EdgeInsets.all(24),
                  child: Text(
                    error.errorCode == MobileScannerErrorCode.permissionDenied
                        ? 'No hay permiso de cámara. Puedes escribir el código.'
                        : 'No se pudo abrir la cámara. Puedes escribir el código.',
                    textAlign: TextAlign.center,
                  ),
                ),
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
            child: Text(
              _wrongCode
                  ? 'Ese QR no es de Rastreador Gg. Prueba con el de tu rastreador.'
                  : 'Apunta al QR del rastreador.',
              textAlign: TextAlign.center,
            ),
          ),
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('Escribir el código'),
          ),
        ],
      ),
    ),
  );
}
