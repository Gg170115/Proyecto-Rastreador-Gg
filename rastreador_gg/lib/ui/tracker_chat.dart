import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../data/tracker_controller.dart';
import '../models/gps_position.dart';

String trackerAnswer(
  String text,
  List<GpsPosition> points, {
  required DateTime now,
  bool demo = false,
}) {
  var q = text.toLowerCase();
  const accents = {'á': 'a', 'é': 'e', 'í': 'i', 'ó': 'o', 'ú': 'u', 'ü': 'u'};
  accents.forEach((from, to) => q = q.replaceAll(from, to));
  bool has(String pattern) => RegExp(pattern).hasMatch(q);
  final latest = points.isEmpty ? null : points.last;
  String scoped(String answer) => demo ? 'Datos de ejemplo. $answer' : answer;
  if (has(r'\b(?:coordenadas|latitud|longitud|donde esta|ubicacion)\b')) {
    return 'Abre Mapa para ver la última ubicación registrada.';
  }
  if (has(
    r'\b(?:rutinas?|horarios?|patron(?:es)?|habitual(?:mente)?|normalmente|suele)\b',
  )) {
    final hourDays = <int, Set<String>>{};
    final totals = <(int, String), int>{};
    for (var i = 1; i < points.length; i++) {
      final a = points[i - 1], b = points[i];
      final start = a.recordedAt.toLocal(), end = b.recordedAt.toLocal();
      final seconds = end.difference(start).inSeconds;
      if (seconds <= 0 ||
          seconds > 120 ||
          start.hour != end.hour ||
          a.speedKmh < 3 ||
          b.speedKmh < 3 ||
          distanceMeters(a, b) < 9) {
        continue;
      }
      final key = (start.hour, DateFormat('yyyy-MM-dd').format(start));
      totals.update(key, (prior) => prior + seconds, ifAbsent: () => seconds);
    }
    for (final e in totals.entries) {
      if (e.value >= 60) hourDays.putIfAbsent(e.key.$1, () => {}).add(e.key.$2);
    }
    final matches = hourDays.entries.where((e) => e.value.length >= 3).toList()
      ..sort((a, b) => b.value.length.compareTo(a.value.length));
    if (matches.isEmpty) {
      return scoped(
        'No hay suficientes lecturas de varios días para confirmar un horario repetido. Los huecos sin lecturas no cuentan como pausas.',
      );
    }
    final lines = matches
        .take(3)
        .map(
          (e) =>
              '• ${e.key.toString().padLeft(2, '0')}:00 a ${(e.key + 1).toString().padLeft(2, '0')}:00, en ${e.value.length} días.',
        );
    return scoped(
      'Se registró movimiento en estas horas:\n${lines.join('\n')}\nNo es una predicción.',
    );
  }
  if (has(r'\b(?:recorrido|distancia|kilometros|historial|huecos|ruta)\b')) {
    if (points.length < 2) {
      return 'No hay suficientes ubicaciones para resumir el recorrido.';
    }
    var meters = 0.0, gaps = 0;
    for (var i = 1; i < points.length; i++) {
      final elapsed = points[i].recordedAt.difference(points[i - 1].recordedAt);
      if (elapsed.inSeconds > 120) {
        gaps++;
      } else if (elapsed > Duration.zero) {
        meters += distanceMeters(points[i - 1], points[i]);
      }
    }
    final km = (meters / 1000).toStringAsFixed(2).replaceAll('.', ',');
    return scoped(
      '$km km registrados en ${points.length} lecturas y $gaps huecos sin datos. Los huecos no cuentan como paradas.',
    );
  }
  final battery = has(r'\b(?:bateria|carga|autonomia|cuanto le queda)\b');
  final signal = has(r'\b(?:senal|cobertura|lte|4g)\b');
  final satellites = has(r'\bsatelites?\b');
  final speed = has(r'\b(?:velocidad|moviendo|movimiento)\b');
  final status = has(
    r'\b(?:lectura|lecturas|activo|activa|conectado|conectada|estado|rastreador|gps)\b',
  );
  if (!(battery || signal || satellites || speed || status)) {
    return 'Solo puedo ayudarte con el rastreador: última lectura, batería, señal, recorrido y rutinas.';
  }
  if (latest == null) {
    return 'Aún no hay lecturas. Revisa la conexión en Dispositivo.';
  }
  final age = now.difference(latest.recordedAt);
  final clock = DateFormat('dd/MM HH:mm').format(latest.recordedAt.toLocal());
  return scoped(
    [
      if (battery)
        latest.batteryPercent == null
            ? 'No se recibió el nivel de batería.'
            : 'Batería: ${latest.batteryPercent!.round()} %.',
      if (signal)
        latest.signalDbm == null
            ? 'No se recibió la señal móvil.'
            : 'Señal móvil: ${latest.signalDbm!.round()} dBm.',
      if (satellites)
        latest.satellites == null
            ? 'No se recibió el número de satélites.'
            : 'Satélites: ${latest.satellites}.',
      if (speed) 'Velocidad: ${latest.speedKmh.toStringAsFixed(1)} km/h.',
      'Última lectura: $clock.',
      if (!demo && (age.isNegative || age.inSeconds > 120))
        'Es un dato anterior; no confirma el estado actual.'
      else if (status && !(battery || signal || satellites || speed) && !demo)
        'Es reciente, pero no confirma que siga conectado ahora.',
    ].join(' '),
  );
}

class TrackerChat extends StatefulWidget {
  const TrackerChat({super.key, required this.tracker});
  final TrackerController tracker;
  @override
  State<TrackerChat> createState() => _TrackerChatState();
}

class _TrackerChatState extends State<TrackerChat> {
  final _input = TextEditingController();
  final _scroll = ScrollController();
  final _messages = <(bool, String)>[];
  late (String, String, String, String, bool, bool) _scope;
  TrackerController get _c => widget.tracker;
  (String, String, String, String, bool, bool) _identity() => (
    _c.settings.accountUsername,
    _c.settings.apiUrl,
    _c.settings.deviceId,
    _c.readToken,
    _c.settings.demoMode,
    _c.requiresLogin,
  );

  @override
  void initState() {
    super.initState();
    _scope = _identity();
    _c.addListener(_accountChanged);
  }

  void _accountChanged() {
    final scope = _identity();
    if (scope == _scope || !mounted) return;
    setState(() {
      _scope = scope;
      _input.clear();
      _messages.clear();
    });
  }

  @override
  void dispose() {
    _c.removeListener(_accountChanged);
    _input.dispose();
    _scroll.dispose();
    super.dispose();
  }

  void _send([String? fromChip]) {
    _accountChanged();
    if (_c.requiresLogin) return;
    final text = (fromChip ?? _input.text).trim();
    if (text.isEmpty) return;
    setState(() {
      _input.clear();
      _messages.add((true, text));
      _messages.add((
        false,
        trackerAnswer(
          text,
          _c.positions,
          now: DateTime.now(),
          demo: _c.settings.demoMode,
        ),
      ));
      if (_messages.length > 40) {
        _messages.removeRange(0, _messages.length - 40);
      }
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scroll.hasClients) return;
      _scroll.jumpTo(_scroll.position.maxScrollExtent);
    });
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: AppBar(title: const Text('Chat')),
      body: SafeArea(
        child: Column(
          children: [
            Expanded(
              child: ListView(
                controller: _scroll,
                padding: const EdgeInsets.all(16),
                children: [
                  if (_messages.isEmpty)
                    const Text('Pregunta por las lecturas de tu rastreador.'),
                  for (final (mine, message) in _messages)
                    Align(
                      alignment: mine
                          ? Alignment.centerRight
                          : Alignment.centerLeft,
                      child: Container(
                        constraints: BoxConstraints(
                          maxWidth: MediaQuery.sizeOf(context).width * .8,
                        ),
                        margin: const EdgeInsets.only(bottom: 8),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 14,
                          vertical: 10,
                        ),
                        decoration: BoxDecoration(
                          color: mine
                              ? colors.secondaryContainer
                              : colors.primaryContainer,
                          borderRadius: BorderRadius.circular(14),
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(
                              mine ? 'Tú' : 'Rastreador Gg',
                              style: const TextStyle(
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                            SelectableText(message),
                          ],
                        ),
                      ),
                    ),
                ],
              ),
            ),
            if (MediaQuery.viewInsetsOf(context).bottom == 0)
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 12),
                child: Wrap(
                  spacing: 6,
                  alignment: WrapAlignment.center,
                  children: [
                    for (final (label, question) in const [
                      ('Última lectura', '¿Cuándo llegó la última lectura?'),
                      ('Batería', '¿Qué batería reportó el rastreador?'),
                      ('Recorrido', 'Resume el recorrido.'),
                      ('Rutinas', '¿Se repite algún horario?'),
                    ])
                      ActionChip(
                        label: Text(label),
                        onPressed: () => _send(question),
                      ),
                  ],
                ),
              ),
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 6, 12, 12),
              child: Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _input,
                      maxLength: 1000,
                      decoration: const InputDecoration(
                        labelText: 'Tu mensaje',
                        counterText: '',
                      ),
                      textInputAction: TextInputAction.send,
                      onSubmitted: (_) => _send(),
                    ),
                  ),
                  const SizedBox(width: 8),
                  IconButton.filled(
                    tooltip: 'Enviar',
                    onPressed: _send,
                    icon: const Icon(Icons.send_rounded),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
