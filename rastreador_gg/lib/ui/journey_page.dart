import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:latlong2/latlong.dart';

import '../data/tracker_controller.dart';
import '../journey/journey_analysis.dart';
import '../journey/journey_monitor.dart';
import '../models/gps_position.dart';
import 'tracker_map.dart';

class JourneyPage extends StatefulWidget {
  const JourneyPage({
    super.key,
    required this.tracker,
    required this.monitor,
    required this.referenceCandidates,
  });
  final TrackerController tracker;
  final JourneyMonitor monitor;
  final List<GpsPosition> referenceCandidates;
  @override
  State<JourneyPage> createState() => _JourneyPageState();
}

class _JourneyPageState extends State<JourneyPage> {
  final _name = TextEditingController(text: 'Ruta habitual');
  double _corridor = 150;
  int _stop = 5, _silence = 3;
  JourneyPlan? _formPlan;
  JourneyMonitor get m => widget.monitor;
  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  void _readPlan() {
    final plan = m.plan;
    if (plan == null || identical(plan, _formPlan)) return;
    _formPlan = plan;
    _name.text = plan.name;
    _corridor = plan.corridorMeters;
    _stop = plan.stopMinutes;
    _silence = plan.silenceMinutes;
  }

  Future<void> _run(Future<void> Function() action) async {
    try {
      await action();
    } on FormatException catch (e) {
      if (mounted) _message(e.message);
    } catch (_) {
      if (mounted) _message('No se pudo completar la operación.');
    }
  }

  void _message(String text) =>
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));
  Future<void> _save({required bool useCurrent}) => _run(() async {
    final reference = useCurrent
        ? widget.referenceCandidates
              .map((p) => RoutePoint(p.latitude, p.longitude))
              .toList()
        : m.plan!.reference;
    await m.savePlan(
      JourneyPlan(
        name: _name.text.trim(),
        reference: reference,
        corridorMeters: _corridor,
        stopMinutes: _stop,
        silenceMinutes: _silence,
        createdAt: DateTime.now().toUtc(),
      ),
    );
    if (mounted && m.error == null) _message('Ruta guardada en este teléfono.');
  });
  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: m,
    builder: (context, _) {
      _readPlan();
      final plan = m.plan, report = m.report;
      return Scaffold(
        appBar: AppBar(title: const Text('Ruta acompañada')),
        body: SafeArea(
          child: m.isLoading
              ? const Center(child: CircularProgressIndicator())
              : SingleChildScrollView(
                  padding: const EdgeInsets.all(20),
                  child: Center(
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 900),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          const Text(
                            'Compara las nuevas ubicaciones con un recorrido que tú guardas. Un desvío necesita dos lecturas consecutivas fuera del margen; una parada necesita lecturas que confirmen su duración.',
                          ),
                          const SizedBox(height: 16),
                          if (widget.tracker.settings.demoMode) _demoSamples(),
                          if (m.analyzing)
                            const LinearProgressIndicator(
                              semanticsLabel: 'Analizando recorrido',
                            ),
                          if (m.error != null)
                            _box(
                              child: Text(
                                m.error!,
                                style: TextStyle(
                                  color: Theme.of(context).colorScheme.error,
                                ),
                              ),
                            ),
                          if (m.isPreview)
                            _box(
                              child: const Row(
                                children: [
                                  Icon(Icons.science_outlined),
                                  SizedBox(width: 10),
                                  Expanded(
                                    child: Text(
                                      'Prueba de ejemplo. No son alertas de tu placa ni se envían al servidor.',
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          if (report != null) ...[
                            _report(report),
                            const SizedBox(height: 16),
                          ],
                          _box(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  plan?.name ?? 'Sin ruta guardada',
                                  style: Theme.of(context).textTheme.titleLarge,
                                ),
                                const SizedBox(height: 8),
                                Text(
                                  plan == null
                                      ? 'Guarda primero un recorrido desde el historial cargado.'
                                      : '${plan.reference.length} puntos · margen ${plan.corridorMeters.round()} m',
                                ),
                                if (m.startedAt != null)
                                  Text('Inicio: ${_date(m.startedAt!)}'),
                                const SizedBox(height: 14),
                                Wrap(
                                  spacing: 10,
                                  runSpacing: 8,
                                  children: [
                                    FilledButton.icon(
                                      onPressed:
                                          m.busy || plan == null || m.active
                                          ? null
                                          : () => _run(m.start),
                                      icon: const Icon(
                                        Icons.play_arrow_rounded,
                                      ),
                                      label: const Text('Iniciar seguimiento'),
                                    ),
                                    OutlinedButton.icon(
                                      onPressed: m.busy || !m.active
                                          ? null
                                          : () => _run(m.stop),
                                      icon: const Icon(Icons.stop_rounded),
                                      label: const Text('Terminar'),
                                    ),
                                    if (m.isPreview)
                                      TextButton(
                                        onPressed: m.clearPreview,
                                        child: const Text('Salir del ejemplo'),
                                      ),
                                  ],
                                ),
                                const SizedBox(height: 10),
                                Text(
                                  widget.tracker.settings.demoMode
                                      ? 'Dispositivo sin conectar. Usa las pruebas para ver los estados.'
                                      : 'Se evalúan las lecturas recibidas después de iniciar el seguimiento.',
                                ),
                              ],
                            ),
                          ),
                          if (plan != null && !m.isPreview) ...[
                            const SizedBox(height: 16),
                            TrackerMap(
                              key: ValueKey(
                                'journey:${plan.createdAt.toIso8601String()}',
                              ),
                              positions: widget.tracker.positions,
                              settings: widget.tracker.settings.copyWith(
                                showTrail: true,
                                geofenceEnabled: false,
                              ),
                              referenceRoute: plan.reference
                                  .map((p) => LatLng(p.latitude, p.longitude))
                                  .toList(),
                            ),
                            const SizedBox(height: 8),
                            const Text(
                              'Línea morada: referencia guardada. Línea azul: ubicaciones cargadas.',
                            ),
                          ],
                          const SizedBox(height: 16),
                          _box(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                Text(
                                  'Guardar un recorrido',
                                  style: Theme.of(context).textTheme.titleLarge,
                                ),
                                const SizedBox(height: 8),
                                Text(
                                  'El período que seleccionaste en Mapa contiene ${widget.referenceCandidates.length} lecturas. Revisa que correspondan a un solo trayecto antes de guardarlo.',
                                ),
                                const SizedBox(height: 16),
                                TextField(
                                  controller: _name,
                                  maxLength: 60,
                                  decoration: const InputDecoration(
                                    labelText: 'Nombre de la ruta',
                                  ),
                                ),
                                const SizedBox(height: 12),
                                _choice<double>(
                                  'Margen permitido',
                                  _corridor,
                                  [
                                    50,
                                    100,
                                    150,
                                    300,
                                    500,
                                    1000,
                                    2000,
                                  ].map((e) => e.toDouble()).toList(),
                                  (v) => '${v.round()} metros',
                                  (v) => setState(() => _corridor = v),
                                ),
                                const SizedBox(height: 14),
                                _choice<int>(
                                  'Parada mínima',
                                  _stop,
                                  const [1, 3, 5, 10, 15, 30, 60],
                                  (v) => '$v minutos',
                                  (v) => setState(() => _stop = v),
                                ),
                                const SizedBox(height: 14),
                                _choice<int>(
                                  'Tiempo sin lecturas',
                                  _silence,
                                  const [1, 2, 3, 5, 10, 15, 30],
                                  (v) => '$v minutos',
                                  (v) => setState(() => _silence = v),
                                ),
                                const SizedBox(height: 16),
                                FilledButton.icon(
                                  onPressed:
                                      m.busy ||
                                          widget.referenceCandidates.length < 2
                                      ? null
                                      : () => _save(useCurrent: true),
                                  icon: const Icon(Icons.save_outlined),
                                  label: const Text('Usar recorrido del mapa'),
                                ),
                                if (plan != null) ...[
                                  const SizedBox(height: 8),
                                  OutlinedButton(
                                    onPressed: m.busy
                                        ? null
                                        : () => _save(useCurrent: false),
                                    child: const Text(
                                      'Actualizar ajustes de esta ruta',
                                    ),
                                  ),
                                  TextButton.icon(
                                    onPressed: m.busy
                                        ? null
                                        : () => _run(m.deletePlan),
                                    icon: const Icon(Icons.delete_outline),
                                    label: const Text('Borrar ruta guardada'),
                                  ),
                                ],
                                const SizedBox(height: 8),
                                const Text(
                                  'Guardar cambios termina el seguimiento actual. La ruta de referencia se conserva solo en este teléfono.',
                                ),
                              ],
                            ),
                          ),
                          const SizedBox(height: 16),
                          const Text(
                            'Los avisos aparecen dentro de la app. No hay notificaciones con la app cerrada ni se identifica la causa de una interrupción. El margen no representa la precisión del GPS y el análisis cubre las lecturas disponibles, hasta 1,000.',
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
        ),
      );
    },
  );
  Widget _demoSamples() => _box(
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          'Probar los avisos',
          style: Theme.of(context).textTheme.titleLarge,
        ),
        const SizedBox(height: 8),
        const Text('Ejemplos sin conectar la placa.'),
        const SizedBox(height: 12),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final sample in [
              (JourneyDemoScenario.following, 'En ruta'),
              (JourneyDemoScenario.deviated, 'Desvío'),
              (JourneyDemoScenario.stopped, 'Parada'),
              (JourneyDemoScenario.noSignal, 'Sin lecturas'),
            ])
              OutlinedButton(
                onPressed: () => m.previewDemo(sample.$1),
                child: Text(sample.$2),
              ),
          ],
        ),
      ],
    ),
  );

  Widget _box({required Widget child}) => Padding(
    padding: const EdgeInsets.only(bottom: 8),
    child: Card(
      child: Padding(padding: const EdgeInsets.all(18), child: child),
    ),
  );
  Widget _choice<T>(
    String label,
    T value,
    List<T> options,
    String Function(T) text,
    ValueChanged<T> onChanged,
  ) {
    final choices = {...options, value}.toList();
    return DropdownButtonFormField<T>(
      key: ValueKey('$label:$value'),
      isExpanded: true,
      initialValue: value,
      decoration: InputDecoration(labelText: label),
      items: [
        for (final v in choices)
          DropdownMenuItem(value: v, child: Text(text(v))),
      ],
      onChanged: (v) {
        if (v != null) onChanged(v);
      },
    );
  }

  Widget _report(JourneyReport report) {
    final warning =
        report.status == JourneyStatus.deviated ||
        report.status == JourneyStatus.noSignal;
    final scheme = Theme.of(context).colorScheme;
    return _box(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                warning ? Icons.warning_amber_rounded : Icons.shield_outlined,
                color: warning ? scheme.error : scheme.primary,
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Semantics(
                  liveRegion: true,
                  child: Text(
                    report.headline,
                    style: Theme.of(context).textTheme.titleLarge,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Text(report.detail),
          if (report.distanceFromRouteMeters != null) ...[
            const SizedBox(height: 14),
            Text(
              'Distancia a la referencia: ${report.distanceFromRouteMeters!.round()} m',
            ),
          ],
          if (report.progressPercent != null &&
              report.status != JourneyStatus.noSignal &&
              (report.distanceFromRouteMeters ?? double.infinity) <=
                  (m.isPreview ? 150 : (m.plan?.corridorMeters ?? 0))) ...[
            const SizedBox(height: 12),
            LinearProgressIndicator(
              value: (report.progressPercent! / 100).clamp(0, 1),
              semanticsLabel: 'Progreso sobre la ruta',
            ),
            const SizedBox(height: 6),
            Text(
              '${report.progressPercent!.round()}% de la referencia · proyección GPS',
            ),
          ],
          if (report.events.isNotEmpty) ...[
            const SizedBox(height: 18),
            Text(
              'Eventos del seguimiento',
              style: Theme.of(context).textTheme.titleMedium,
            ),
            for (final event in report.events.reversed.take(8))
              Padding(
                padding: const EdgeInsets.only(top: 12),
                child: Text('${_date(event.occurredAt)}\n${event.description}'),
              ),
          ],
        ],
      ),
    );
  }
}

String _date(DateTime time) =>
    DateFormat('dd/MM · HH:mm:ss').format(time.toLocal());
