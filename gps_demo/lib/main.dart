import 'package:flutter/material.dart';
import 'package:geolocator/geolocator.dart';

import 'location_controller.dart';

void main() => runApp(const GpsApp());

class GpsApp extends StatelessWidget {
  const GpsApp({super.key});

  @override
  Widget build(BuildContext context) => MaterialApp(
    debugShowCheckedModeBanner: false,
    title: 'GPS en vivo',
    theme: ThemeData(
      useMaterial3: true,
      colorScheme: ColorScheme.fromSeed(seedColor: const Color(0xFF116863)),
      scaffoldBackgroundColor: const Color(0xFFF3F7F6),
    ),
    home: const GpsScreen(),
  );
}

class GpsScreen extends StatefulWidget {
  const GpsScreen({super.key});

  @override
  State<GpsScreen> createState() => _GpsScreenState();
}

class _GpsScreenState extends State<GpsScreen> with WidgetsBindingObserver {
  final _location = LocationController();

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // The permission dialog can briefly make the app inactive, not paused.
    if ((state == AppLifecycleState.paused ||
            state == AppLifecycleState.hidden) &&
        (_location.tracking || _location.state == TrackingState.starting)) {
      _location.stop();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _location.dispose();
    super.dispose();
  }

  String _time(DateTime value) {
    final time = value.toLocal();
    String two(int n) => n.toString().padLeft(2, '0');
    return '${two(time.hour)}:${two(time.minute)}:${two(time.second)}';
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    body: SafeArea(
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 480),
          child: ListenableBuilder(
            listenable: _location,
            builder: (context, _) {
              final theme = Theme.of(context);
              final colors = theme.colorScheme;
              final p = _location.position;
              final state = _location.state;
              final (label, detail) = switch (state) {
                TrackingState.idle => (
                  'Sin seguimiento',
                  'Pulsa Iniciar ubicación para obtener una lectura.',
                ),
                TrackingState.starting => (
                  'Verificando permisos',
                  'Responde a la solicitud del sistema si aparece.',
                ),
                TrackingState.waiting => (
                  'Buscando ubicación',
                  'Esperando la primera lectura del dispositivo.',
                ),
                TrackingState.live => (
                  'Ubicación en vivo',
                  'Las coordenadas se actualizan al recibir una lectura.',
                ),
                TrackingState.denied => (
                  'Permiso no concedido',
                  'Puedes volver a intentarlo para permitir la ubicación.',
                ),
                TrackingState.blocked => (
                  'Permiso bloqueado',
                  'Permite la ubicación en los ajustes de la app y vuelve a iniciar.',
                ),
                TrackingState.disabled => (
                  'Ubicación desactivada',
                  'Activa la ubicación del dispositivo y vuelve a intentar.',
                ),
                TrackingState.error => (
                  'Sin lecturas nuevas',
                  'No se pudo continuar. Vuelve a iniciar el seguimiento.',
                ),
              };
              return ListView(
                padding: const EdgeInsets.fromLTRB(20, 26, 20, 24),
                children: [
                  const Text(
                    'DESARROLLO DE APLICACIONES MÓVILES · U4',
                    style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w700,
                      letterSpacing: .7,
                    ),
                  ),
                  const SizedBox(height: 7),
                  Text(
                    'GPS en vivo',
                    style: theme.textTheme.headlineMedium?.copyWith(
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                  const SizedBox(height: 8),
                  const Text(
                    'Consulta la ubicación del teléfono en tiempo real.',
                  ),
                  const SizedBox(height: 19),
                  DecoratedBox(
                    decoration: BoxDecoration(
                      color: state == TrackingState.live
                          ? colors.primaryContainer
                          : colors.surfaceContainerHighest,
                      borderRadius: BorderRadius.circular(18),
                    ),
                    child: Padding(
                      padding: const EdgeInsets.all(15),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Icon(
                            state == TrackingState.live
                                ? Icons.gps_fixed
                                : Icons.location_searching,
                            color: colors.primary,
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  label,
                                  style: const TextStyle(
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                                const SizedBox(height: 4),
                                Text(detail, style: theme.textTheme.bodySmall),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(height: 14),
                  Card(
                    color: colors.surface,
                    elevation: 0,
                    margin: EdgeInsets.zero,
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 16,
                        vertical: 10,
                      ),
                      child: Column(
                        children: [
                          _Metric(
                            'Latitud',
                            p == null
                                ? '—'
                                : '${p.latitude.toStringAsFixed(6)}°',
                          ),
                          const Divider(height: 1),
                          _Metric(
                            'Longitud',
                            p == null
                                ? '—'
                                : '${p.longitude.toStringAsFixed(6)}°',
                          ),
                          const Divider(height: 1),
                          _Metric(
                            'Precisión estimada',
                            p == null
                                ? '—'
                                : '± ${p.accuracy.toStringAsFixed(1)} m',
                          ),
                          const Divider(height: 1),
                          _Metric(
                            'Última lectura',
                            p == null ? '—' : _time(p.timestamp),
                          ),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(height: 18),
                  FilledButton.icon(
                    onPressed: state == TrackingState.starting
                        ? null
                        : _location.tracking
                        ? () => _location.stop()
                        : _location.start,
                    icon: Icon(
                      _location.tracking ? Icons.stop : Icons.gps_fixed,
                    ),
                    label: Text(
                      _location.tracking
                          ? 'Detener seguimiento'
                          : 'Iniciar ubicación',
                    ),
                  ),
                  if (state == TrackingState.blocked ||
                      state == TrackingState.disabled)
                    OutlinedButton(
                      onPressed: () async {
                        final opened = state == TrackingState.blocked
                            ? await Geolocator.openAppSettings()
                            : await Geolocator.openLocationSettings();
                        if (!opened && context.mounted) {
                          ScaffoldMessenger.of(context).showSnackBar(
                            const SnackBar(
                              content: Text(
                                'Abre los ajustes del dispositivo de forma manual.',
                              ),
                            ),
                          );
                        }
                      },
                      child: const Text('Abrir ajustes'),
                    ),
                  const SizedBox(height: 8),
                  Text(
                    'Solo mientras la app está abierta. No se guarda ni se comparte tu ubicación.',
                    textAlign: TextAlign.center,
                    style: theme.textTheme.bodySmall,
                  ),
                ],
              );
            },
          ),
        ),
      ),
    ),
  );
}

class _Metric extends StatelessWidget {
  const _Metric(this.label, this.value);
  final String label;
  final String value;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 9),
    child: Row(
      children: [
        Expanded(child: Text(label)),
        const SizedBox(width: 8),
        Flexible(
          child: Text(
            value,
            textAlign: TextAlign.end,
            style: const TextStyle(fontWeight: FontWeight.w700),
          ),
        ),
      ],
    ),
  );
}
