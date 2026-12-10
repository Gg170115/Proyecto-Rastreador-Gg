import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';
import 'package:url_launcher/url_launcher.dart';

import '../data/tracker_controller.dart';
import '../models/app_settings.dart';
import '../models/gps_position.dart';
import '../journey/journey_monitor.dart';
import 'journey_page.dart';
import 'tracker_map.dart';
import 'tracker_chat.dart';

class TrackerShell extends StatefulWidget {
  const TrackerShell({
    super.key,
    required this.controller,
    required this.journey,
  });
  final TrackerController controller;
  final JourneyMonitor journey;
  @override
  State<TrackerShell> createState() => _TrackerShellState();
}

class _TrackerShellState extends State<TrackerShell> {
  int _tab = 4;
  int _days = 1;
  double? _radiusDraft;
  TrackerController get c => widget.controller;
  AppSettings get s => c.settings;
  void _openJourney() => Navigator.of(context).push(
    MaterialPageRoute<void>(
      builder: (_) => JourneyPage(
        tracker: c,
        monitor: widget.journey,
        referenceCandidates: List.of(_filtered),
      ),
    ),
  );
  List<GpsPosition> get _filtered {
    if (_days == 0) return c.positions;
    final since = DateTime.now().toUtc().subtract(Duration(days: _days));
    return c.positions.where((p) => !p.recordedAt.isBefore(since)).toList();
  }

  Future<void> _save(AppSettings value) async {
    try {
      await c.updateSettings(value);
    } catch (e) {
      if (mounted) {
        _message(
          context,
          e is FormatException
              ? e.message
              : 'No se pudieron guardar los ajustes.',
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final wide = MediaQuery.sizeOf(context).width >= 900;
    final pages = [
      _mapPage,
      _historyPage,
      _devicePage,
      _settingsPage,
      _summaryPage,
      _batteryPage,
    ];
    final nav = [
      (4, 'Resumen', Icons.dashboard_outlined),
      (0, 'Mapa', Icons.map_outlined),
      (2, 'Dispositivo', Icons.developer_board_rounded),
      if (wide) (5, 'Batería', Icons.battery_5_bar_rounded),
      (1, 'Historial', Icons.route_outlined),
      (3, 'Ajustes', Icons.tune_rounded),
    ];
    final selected = nav.indexWhere(
      (item) => item.$1 == (!wide && _tab == 5 ? 4 : _tab),
    );
    final body = SafeArea(
      child: Column(
        children: [
          Container(
            color: Theme.of(context).brightness == Brightness.dark
                ? const Color(0xFF202A43)
                : const Color(0xFF234587),
            padding: const EdgeInsets.fromLTRB(22, 16, 14, 16),
            child: Row(
              children: [
                Container(
                  padding: const EdgeInsets.all(9),
                  decoration: BoxDecoration(
                    color: Colors.white.withValues(alpha: .15),
                    borderRadius: BorderRadius.circular(13),
                  ),
                  child: const Icon(
                    Icons.radar_rounded,
                    color: Colors.white,
                    size: 26,
                  ),
                ),
                const SizedBox(width: 11),
                const Expanded(
                  child: Text(
                    'Rastreador Gg',
                    softWrap: true,
                    style: TextStyle(
                      color: Colors.white,
                      fontSize: 21,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
                IconButton(
                  tooltip: 'Chat',
                  color: Colors.white,
                  onPressed: () => Navigator.of(context).push(
                    MaterialPageRoute<void>(
                      builder: (_) => TrackerChat(tracker: c),
                    ),
                  ),
                  icon: const Icon(Icons.chat_bubble_outline_rounded),
                ),
                IconButton(
                  tooltip: 'Ruta acompañada',
                  color: Colors.white,
                  onPressed: _openJourney,
                  icon: const Icon(Icons.shield_outlined),
                ),
                IconButton(
                  tooltip: s.demoMode
                      ? 'Actualizar recorrido'
                      : 'Actualizar ubicación',
                  color: Colors.white,
                  onPressed: c.isLoading ? null : c.refresh,
                  icon: c.isLoading
                      ? const SizedBox(
                          width: 22,
                          height: 22,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.sync_rounded),
                ),
              ],
            ),
          ),
          Expanded(
            child: RefreshIndicator(
              onRefresh: c.refresh,
              child: SingleChildScrollView(
                key: ValueKey(_tab),
                physics: const AlwaysScrollableScrollPhysics(),
                padding: const EdgeInsets.fromLTRB(20, 4, 20, 28),
                child: Align(
                  alignment: Alignment.topCenter,
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 1040),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        if (s.demoMode)
                          Align(
                            alignment: Alignment.centerRight,
                            child: c.requireLogin
                                ? TextButton.icon(
                                    onPressed: c.exitDemo,
                                    icon: const Icon(Icons.science_outlined),
                                    label: const Text(
                                      'Salir de la demostración',
                                    ),
                                  )
                                : const Padding(
                                    padding: EdgeInsets.only(top: 8),
                                    child: Text('Demostración'),
                                  ),
                          ),
                        if (c.error != null)
                          _notice(
                            Icons.cloud_off_rounded,
                            'No se pudo sincronizar',
                            c.error!,
                            error: true,
                          ),
                        pages[_tab](),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
    return Scaffold(
      body: wide
          ? Row(
              children: [
                NavigationRail(
                  selectedIndex: selected,
                  labelType: NavigationRailLabelType.all,
                  onDestinationSelected: (v) =>
                      setState(() => _tab = nav[v].$1),
                  destinations: [
                    for (final item in nav)
                      NavigationRailDestination(
                        icon: Icon(item.$3),
                        label: Text(item.$2),
                      ),
                  ],
                ),
                Expanded(child: body),
              ],
            )
          : body,
      bottomNavigationBar: wide
          ? null
          : NavigationBar(
              selectedIndex: selected,
              onDestinationSelected: (v) => setState(() => _tab = nav[v].$1),
              destinations: [
                for (final item in nav)
                  NavigationDestination(icon: Icon(item.$3), label: item.$2),
              ],
            ),
    );
  }

  Widget _heading(
    String title,
    String subtitle, {
    Widget? trailing,
    bool compact = false,
  }) => Padding(
    padding: EdgeInsets.symmetric(vertical: compact ? 12 : 18),
    child: Wrap(
      alignment: WrapAlignment.spaceBetween,
      crossAxisAlignment: WrapCrossAlignment.center,
      spacing: 16,
      runSpacing: 12,
      children: [
        Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              title,
              style: compact
                  ? Theme.of(context).textTheme.headlineSmall
                  : Theme.of(context).textTheme.headlineLarge,
            ),
            if (subtitle.isNotEmpty) ...[
              const SizedBox(height: 5),
              Text(subtitle, style: Theme.of(context).textTheme.bodyMedium),
            ],
          ],
        ),
        ?trailing,
      ],
    ),
  );

  Widget _summaryPage() {
    final latest = c.latest;
    final batteryReading = c.latestBatteryReading;
    final battery = batteryReading?.batteryPercent;
    final signal = latest?.signalDbm;
    final colors = Theme.of(context).colorScheme;
    final stats = [
      _summaryTile(
        label: 'Batería aprox.',
        value: battery == null ? 'Sin dato' : '${battery.round()} %',
        note: batteryReading == null
            ? null
            : 'Últ. est. · ${_positionTime(batteryReading.recordedAt)}',
        icon: Icons.battery_5_bar_rounded,
        fill: colors.surface,
        ink: colors.onSurface,
        onTap: () => setState(() => _tab = 5),
      ),
      _summaryTile(
        label: 'Velocidad',
        value: latest == null
            ? 'Sin dato'
            : '${latest.speedKmh.toStringAsFixed(1)} km/h',
        icon: Icons.speed_rounded,
        fill: colors.surface,
        ink: colors.onSurface,
      ),
      _summaryTile(
        label: 'Satélites',
        value: latest?.satellites?.toString() ?? 'Sin dato',
        icon: Icons.satellite_alt_outlined,
        fill: colors.surface,
        ink: colors.onSurface,
      ),
      _summaryTile(
        label: 'Señal móvil',
        value: signal == null ? 'Sin dato' : '${signal.round()} dBm',
        icon: Icons.signal_cellular_alt_rounded,
        fill: colors.surface,
        ink: colors.onSurface,
        onTap: () => setState(() => _tab = 2),
      ),
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _heading('Resumen', '', compact: true),
        Card(
          color: colors.surface,
          surfaceTintColor: Colors.transparent,
          child: ListTile(
            leading: Icon(Icons.location_on_outlined, color: colors.primary),
            title: Text(latest == null ? 'Ubicación' : _coordinates(latest)),
            subtitle: Text(
              latest == null
                  ? 'Aún no hay una posición'
                  : _positionTime(latest.recordedAt),
            ),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => setState(() => _tab = 0),
          ),
        ),
        const SizedBox(height: 10),
        LayoutBuilder(
          builder: (context, constraints) {
            final largeText = MediaQuery.textScalerOf(context).scale(1) > 1.2;
            if (constraints.maxWidth < 315 || largeText) {
              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: stats,
              );
            }
            final columns = constraints.maxWidth >= 620 ? 4 : 2;
            return Wrap(
              children: [
                for (final tile in stats)
                  SizedBox(width: constraints.maxWidth / columns, child: tile),
              ],
            );
          },
        ),
      ],
    );
  }

  Widget _summaryTile({
    required String label,
    required String value,
    required IconData icon,
    required Color fill,
    required Color ink,
    String? note,
    VoidCallback? onTap,
  }) => Card(
    color: fill,
    surfaceTintColor: Colors.transparent,
    clipBehavior: Clip.antiAlias,
    child: InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(icon, color: Theme.of(context).colorScheme.primary, size: 22),
            const SizedBox(height: 4),
            Text(label, style: TextStyle(color: ink)),
            Text(
              value,
              style: TextStyle(color: ink, fontWeight: FontWeight.bold),
            ),
            if (note != null)
              Text(note, style: Theme.of(context).textTheme.bodySmall),
          ],
        ),
      ),
    ),
  );

  Widget _batteryPage() {
    final battery = c.latestBatteryReading;
    final level = battery?.batteryPercent;
    final colors = Theme.of(context).colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _heading('Batería', '', compact: true),
        _panel(
          child: Column(
            children: [
              Icon(
                Icons.battery_5_bar_rounded,
                size: 72,
                color: colors.primary,
              ),
              Text(
                level == null ? 'Nivel no disponible' : '${level.round()} %',
                style: Theme.of(context).textTheme.headlineMedium,
              ),
              if (level != null) ...[
                const SizedBox(height: 12),
                Semantics(
                  label: 'Nivel de batería',
                  value: '${level.round()} por ciento',
                  child: LinearProgressIndicator(
                    value: level / 100,
                    minHeight: 10,
                    borderRadius: BorderRadius.circular(6),
                  ),
                ),
              ],
              if (battery != null && level != null)
                Padding(
                  padding: const EdgeInsets.only(top: 12),
                  child: Text(
                    '${s.demoMode ? "Ejemplo" : "Última estimación"}: ${_positionTime(battery.recordedAt)}',
                  ),
                )
              else
                const Padding(
                  padding: EdgeInsets.only(top: 10),
                  child: Text(
                    'El rastreador aún no ha enviado el nivel de batería.',
                  ),
                ),
              if (!s.demoMode)
                const Padding(
                  padding: EdgeInsets.only(top: 10),
                  child: Text(
                    'Al cargar por USB la placa pausa los envíos. El porcentaje es de la última medición.',
                    textAlign: TextAlign.center,
                  ),
                ),
            ],
          ),
        ),
        const SizedBox(height: 12),
        OutlinedButton.icon(
          icon: const Icon(Icons.developer_board_rounded),
          label: const Text('Ver dispositivo'),
          onPressed: () => setState(() => _tab = 2),
        ),
      ],
    );
  }

  Widget _mapPage() {
    final latest = c.latest;
    final points = _filtered;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _heading('Mapa', '', compact: true),
        _periods(),
        const SizedBox(height: 16),
        TrackerMap(
          key: ValueKey('$_days:${s.demoMode}:${s.apiUrl}:${s.deviceId}'),
          positions: points,
          settings: s,
        ),
        const SizedBox(height: 12),
        _panel(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _section('Posición', Icons.location_on_outlined),
              if (latest == null) ...[
                const Text('Aún no hay una ubicación.'),
              ] else ...[
                Text(
                  _coordinates(latest),
                  style: Theme.of(context).textTheme.titleLarge,
                ),
                const SizedBox(height: 6),
                Text(_positionTime(latest.recordedAt)),
                const SizedBox(height: 14),
                Wrap(
                  spacing: 10,
                  runSpacing: 8,
                  children: [
                    FilledButton.icon(
                      onPressed: () => _openMaps(context, latest),
                      icon: const Icon(Icons.directions_outlined),
                      label: const Text('Cómo llegar'),
                    ),
                    OutlinedButton.icon(
                      onPressed: () => _copy(
                        context,
                        '${latest.latitude}, ${latest.longitude}',
                        'Coordenadas copiadas',
                      ),
                      icon: const Icon(Icons.copy_rounded),
                      label: const Text('Copiar'),
                    ),
                  ],
                ),
              ],
            ],
          ),
        ),
        const SizedBox(height: 12),
        _fenceNotice(),
      ],
    );
  }

  Widget _periods() => Wrap(
    spacing: 8,
    runSpacing: 6,
    children: [
      for (final choice in [(1, 'Últimas 24 h'), (7, '7 días'), (0, 'Todo')])
        ChoiceChip(
          label: Text(choice.$2),
          selected: _days == choice.$1,
          onSelected: (_) => setState(() => _days = choice.$1),
        ),
    ],
  );

  Widget _historyPage() {
    final points = _filtered.reversed.toList();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _heading('Historial', ''),
        _periods(),
        const SizedBox(height: 12),
        Wrap(
          spacing: 12,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            Text('${points.length} ubicaciones disponibles'),
            OutlinedButton.icon(
              onPressed: points.isEmpty
                  ? null
                  : () => _copy(
                      context,
                      'recorded_at_utc,latitude,longitude,speed_kmh,altitude_m,battery_percent,satellites\n${_filtered.map((p) => '${p.recordedAt.toIso8601String()},${p.latitude},${p.longitude},${p.speedKmh},${p.altitudeM ?? ''},${p.batteryPercent ?? ''},${p.satellites ?? ''}').join('\n')}',
                      'Historial copiado',
                    ),
              icon: const Icon(Icons.file_copy_outlined),
              label: const Text('Copiar historial'),
            ),
          ],
        ),
        const SizedBox(height: 14),
        if (points.isEmpty)
          _panel(
            child: const Column(
              children: [
                Icon(Icons.explore_off_outlined, size: 42),
                SizedBox(height: 12),
                Text('No hay ubicaciones en este período.'),
              ],
            ),
          ),
        for (final point in points.take(150))
          Padding(
            padding: const EdgeInsets.only(bottom: 10),
            child: _panel(
              padding: 6,
              child: ListTile(
                leading: CircleAvatar(
                  child: Icon(
                    point.speedKmh > 2
                        ? Icons.navigation_outlined
                        : Icons.location_on_outlined,
                  ),
                ),
                title: Text(
                  _date(point.recordedAt),
                  style: const TextStyle(fontWeight: FontWeight.w700),
                ),
                subtitle: Text(
                  '${point.latitude.toStringAsFixed(5)}, ${point.longitude.toStringAsFixed(5)}\n${point.speedKmh.toStringAsFixed(1)} km/h',
                ),
                isThreeLine: true,
                trailing: const Icon(Icons.chevron_right_rounded),
                onTap: () => _positionDetail(context, point),
              ),
            ),
          ),
        if (points.length > 150)
          const Text('Se muestran las 150 ubicaciones más recientes.'),
      ],
    );
  }

  Widget _devicePage() {
    final latest = c.latest;
    final battery = c.latestBatteryReading;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _heading('Dispositivo', ''),
        _panel(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (!s.demoMode && s.accountUsername.isNotEmpty)
                _section('Vinculado a tu cuenta', Icons.link_rounded),
              _detail(
                'Hora GPS',
                latest == null ? 'Aún no recibida' : _date(latest.recordedAt),
              ),
              _detail(
                'Señal móvil',
                latest?.signalDbm == null
                    ? 'Sin medición'
                    : '${latest!.signalDbm!.round()} dBm',
              ),
              _detail(
                'Batería aprox.',
                battery == null
                    ? 'Sin medición'
                    : '${battery.batteryPercent!.round()} % · ${_positionTime(battery.recordedAt)}',
              ),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  OutlinedButton.icon(
                    onPressed: () => setState(() => _tab = 5),
                    icon: const Icon(Icons.battery_5_bar_rounded),
                    label: const Text('Ver batería'),
                  ),
                  OutlinedButton.icon(
                    onPressed: () => setState(() => _tab = 3),
                    icon: const Icon(Icons.manage_accounts_outlined),
                    label: const Text('Cuenta y ajustes'),
                  ),
                ],
              ),
              ExpansionTile(
                tilePadding: EdgeInsets.zero,
                title: const Text('Detalles del dispositivo'),
                children: [
                  _detail('Modelo', 'LILYGO T-SIM7670G-S3'),
                  if (!s.demoMode)
                    const Text(
                      'Sin cable: vuelve a enviar por la red celular automáticamente.',
                    ),
                  if (s.alias != 'Mi rastreador') _detail('Nombre', s.alias),
                  if (!c.requireLogin) _detail('ID', s.deviceId),
                  _detail(
                    'Última actualización',
                    c.lastSyncedAt == null
                        ? 'No disponible'
                        : _date(c.lastSyncedAt!),
                  ),
                  _detail(
                    'Altitud',
                    latest?.altitudeM == null
                        ? 'Sin dato'
                        : '${latest!.altitudeM!.round()} m',
                  ),
                  _detail(
                    'Actualizaciones',
                    'Cada ${s.pollSeconds} s mientras la app está abierta',
                  ),
                ],
              ),
            ],
          ),
        ),
        const SizedBox(height: 18),
        _panel(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _section('Zona segura', Icons.shield_outlined),
              const SizedBox(height: 8),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('Supervisar zona'),
                value: s.geofenceEnabled,
                onChanged: s.geofenceLatitude == null
                    ? null
                    : (v) => _save(s.copyWith(geofenceEnabled: v)),
              ),
              if (s.geofenceLatitude != null)
                _detail(
                  'Centro',
                  '${s.geofenceLatitude!.toStringAsFixed(5)}, ${s.geofenceLongitude!.toStringAsFixed(5)}',
                ),
              _detail(
                'Radio',
                '${(_radiusDraft ?? s.geofenceRadiusM).round()} metros',
              ),
              Slider(
                value: (_radiusDraft ?? s.geofenceRadiusM).clamp(100, 5000),
                min: 100,
                max: 5000,
                divisions: 49,
                label: '${(_radiusDraft ?? s.geofenceRadiusM).round()} m',
                semanticFormatterCallback: (v) => '${v.round()} metros',
                onChanged: (v) => setState(() => _radiusDraft = v),
                onChangeEnd: (v) {
                  setState(() => _radiusDraft = null);
                  _save(s.copyWith(geofenceRadiusM: v));
                },
              ),
              OutlinedButton.icon(
                onPressed: latest == null
                    ? null
                    : () => _save(
                        s.copyWith(
                          geofenceLatitude: latest.latitude,
                          geofenceLongitude: latest.longitude,
                          geofenceEnabled: true,
                        ),
                      ),
                icon: const Icon(Icons.add_location_alt_outlined),
                label: const Text('Usar última ubicación como centro'),
              ),
              const SizedBox(height: 10),
              const Text('Solo avisa con la app abierta.'),
            ],
          ),
        ),
        const SizedBox(height: 16),
        _fenceNotice(),
      ],
    );
  }

  Widget _settingsPage() => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      _heading('Ajustes', '', compact: true),
      if (c.requireLogin && s.accountUsername.isNotEmpty) ...[
        _panel(
          padding: 16,
          child: _ReportingRateCard(
            key: ValueKey('${s.accountUsername}:${s.deviceId}'),
            controller: c,
          ),
        ),
        const SizedBox(height: 8),
      ],
      _panel(
        padding: 16,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _section('Apariencia', Icons.palette_outlined),
            DropdownButtonFormField<String>(
              isExpanded: true,
              initialValue: s.theme,
              decoration: const InputDecoration(labelText: 'Tema'),
              items: const [
                DropdownMenuItem(value: 'system', child: Text('Del teléfono')),
                DropdownMenuItem(value: 'light', child: Text('Claro')),
                DropdownMenuItem(value: 'dark', child: Text('Oscuro')),
              ],
              onChanged: (v) {
                if (v != null) _save(s.copyWith(theme: v));
              },
            ),
            ExpansionTile(
              tilePadding: EdgeInsets.zero,
              title: const Text('Accesibilidad'),
              children: [
                _switch(
                  'Texto grande',
                  '',
                  s.largeText,
                  (v) => _save(s.copyWith(largeText: v)),
                ),
                _switch(
                  'Contraste alto',
                  '',
                  s.highContrast,
                  (v) => _save(s.copyWith(highContrast: v)),
                ),
                _switch(
                  'Reducir movimiento',
                  '',
                  s.reduceMotion,
                  (v) => _save(s.copyWith(reduceMotion: v)),
                ),
              ],
            ),
          ],
        ),
      ),
      const SizedBox(height: 8),
      _settingsGroup('Mapa', Icons.map_outlined, [
        _switch(
          'Mostrar recorrido',
          '',
          s.showTrail,
          (v) => _save(s.copyWith(showTrail: v)),
        ),
        _switch(
          'Seguir rastreador',
          '',
          s.followDevice,
          (v) => _save(s.copyWith(followDevice: v)),
        ),
        DropdownButtonFormField<int>(
          isExpanded: true,
          initialValue: [5, 15, 30, 60].contains(s.pollSeconds)
              ? s.pollSeconds
              : null,
          decoration: const InputDecoration(labelText: 'Consultar mapa cada'),
          items: [
            for (final n in [5, 15, 30, 60])
              DropdownMenuItem(value: n, child: Text('$n segundos')),
          ],
          onChanged: (v) {
            if (v != null) _save(s.copyWith(pollSeconds: v));
          },
        ),
      ]),
      const SizedBox(height: 8),
      if (c.requireLogin && s.accountUsername.isNotEmpty)
        _settingsGroup('Mi cuenta', Icons.account_circle_outlined, [
          Align(
            alignment: Alignment.centerLeft,
            child: Text(s.accountUsername),
          ),
          const SizedBox(height: 8),
          TextFormField(
            initialValue: s.alias,
            maxLength: 80,
            decoration: const InputDecoration(
              labelText: 'Nombre del dispositivo',
              counterText: '',
            ),
            onFieldSubmitted: (value) {
              if (value.trim().isNotEmpty) {
                _save(s.copyWith(alias: value.trim()));
              }
            },
          ),
          const SizedBox(height: 8),
          OutlinedButton.icon(
            icon: const Icon(Icons.logout),
            label: const Text('Cerrar sesión'),
            onPressed: () async {
              try {
                await c.signOut();
              } catch (_) {
                if (mounted) _message(context, 'No se pudo cerrar la sesión.');
              }
            },
          ),
        ]),
      if (c.requireLogin && s.accountUsername.isNotEmpty)
        _settingsGroup('Conexión avanzada', Icons.settings_ethernet, [
          const Text('Servidor'),
          SelectableText(s.apiUrl),
          const SizedBox(height: 8),
          const Text('ID del dispositivo'),
          SelectableText(s.deviceId),
        ]),
      if (!c.requireLogin)
        _settingsGroup('Conexión avanzada', Icons.settings_ethernet, [
          ConnectionForm(controller: c),
        ]),
      const SizedBox(height: 8),
      _settingsGroup('Privacidad', Icons.lock_outline, const [
        Text(
          'El chat usa las lecturas de la app sin enviarlas a otro servicio.',
        ),
      ]),
    ],
  );

  Widget _settingsGroup(String title, IconData icon, List<Widget> children) =>
      Card(
        child: ExpansionTile(
          leading: Icon(icon, color: Theme.of(context).colorScheme.primary),
          title: Text(title),
          childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 14),
          expandedCrossAxisAlignment: CrossAxisAlignment.stretch,
          children: children,
        ),
      );

  Widget _switch(
    String title,
    String subtitle,
    bool value,
    ValueChanged<bool> onChanged,
  ) => SwitchListTile(
    contentPadding: EdgeInsets.zero,
    title: Text(title),
    subtitle: subtitle.isEmpty ? null : Text(subtitle),
    value: value,
    onChanged: onChanged,
  );
  Widget _panel({required Widget child, double padding = 20}) => Card(
    child: Padding(padding: EdgeInsets.all(padding), child: child),
  );
  Widget _section(String title, IconData icon) => Padding(
    padding: const EdgeInsets.only(bottom: 14),
    child: Row(
      children: [
        Icon(icon, color: Theme.of(context).colorScheme.primary),
        const SizedBox(width: 10),
        Expanded(
          child: Text(
            title,
            style: Theme.of(context).textTheme.titleMedium
                ?.copyWith(fontWeight: FontWeight.w800),
          ),
        ),
      ],
    ),
  );
  Widget _notice(
    IconData icon,
    String title,
    String text, {
    bool error = false,
    Widget? action,
  }) => Padding(
    padding: const EdgeInsets.only(bottom: 10),
    child: Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: error
            ? Theme.of(context).colorScheme.errorContainer
            : Theme.of(context).colorScheme.secondaryContainer,
        borderRadius: BorderRadius.circular(16),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, size: 22),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: const TextStyle(fontWeight: FontWeight.w800),
                ),
                const SizedBox(height: 4),
                Text(text),
                ?action,
              ],
            ),
          ),
        ],
      ),
    ),
  );
  Widget _detail(String label, String value) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 7),
    child: Wrap(
      alignment: WrapAlignment.spaceBetween,
      spacing: 16,
      runSpacing: 4,
      children: [
        Text(label),
        Text(value, style: const TextStyle(fontWeight: FontWeight.w700)),
      ],
    ),
  );
  Widget _fenceNotice() {
    if (!s.geofenceEnabled || s.geofenceLatitude == null || c.latest == null) {
      return const SizedBox.shrink();
    }
    final center = GpsPosition(
      id: 0,
      latitude: s.geofenceLatitude!,
      longitude: s.geofenceLongitude!,
      recordedAt: c.latest!.recordedAt,
      speedKmh: 0,
    );
    final distance = distanceMeters(center, c.latest!);
    final outside = distance > s.geofenceRadiusM;
    return _notice(
      outside ? Icons.warning_amber_rounded : Icons.verified_user_outlined,
      outside
          ? 'Última lectura fuera de la zona'
          : 'Última lectura dentro de la zona',
      '${distance.round()} m del centro · radio ${s.geofenceRadiusM.round()} m${s.demoMode ? ' · ejemplo simulado' : ''}',
      error: outside,
    );
  }
}

class ConnectionForm extends StatefulWidget {
  const ConnectionForm({super.key, required this.controller});
  final TrackerController controller;
  @override
  State<ConnectionForm> createState() => _ConnectionFormState();
}

class _ConnectionFormState extends State<ConnectionForm> {
  final _form = GlobalKey<FormState>();
  late final TextEditingController _url, _device, _alias, _token;
  late bool _demo;
  bool _visible = false, _saving = false;
  @override
  void initState() {
    super.initState();
    final s = widget.controller.settings;
    _url = TextEditingController(text: s.apiUrl);
    _device = TextEditingController(text: s.deviceId);
    _alias = TextEditingController(text: s.alias);
    _token = TextEditingController(text: widget.controller.readToken);
    _demo = s.demoMode;
  }

  @override
  void dispose() {
    for (final field in [_url, _device, _alias, _token]) {
      field.dispose();
    }
    super.dispose();
  }

  Future<void> _submit() async {
    if (!_form.currentState!.validate()) return;
    setState(() => _saving = true);
    try {
      await widget.controller.updateSettings(
        widget.controller.settings.copyWith(
          apiUrl: _url.text.trim(),
          deviceId: _device.text.trim(),
          alias: _alias.text.trim(),
          demoMode: _demo,
        ),
        token: _token.text.trim(),
      );
      if (mounted) {
        _message(
          context,
          widget.controller.error ??
              (_demo
                  ? 'Datos de prueba activados'
                  : 'Conexión guardada y consultada'),
        );
      }
    } catch (e) {
      if (mounted) {
        _message(
          context,
          e is FormatException ? e.message : 'No se pudo guardar la conexión.',
        );
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) => Card(
    child: Padding(
      padding: const EdgeInsets.all(20),
      child: Form(
        key: _form,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              'Conecta tu rastreador',
              style: Theme.of(context).textTheme.titleLarge,
            ),
            const SizedBox(height: 6),
            const Text('GPS del ESP32 → servidor → tu teléfono'),
            if (const String.fromEnvironment('RASTRO_API_URL').isNotEmpty)
              OutlinedButton.icon(
                icon: const Icon(Icons.cloud_outlined),
                label: const Text('Conectar por internet'),
                onPressed: () => setState(() {
                  _demo = false;
                  _url.text = const String.fromEnvironment('RASTRO_API_URL');
                  _device.text = 'esp32-001';
                }),
              ),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('Usar datos de prueba'),
              subtitle: const Text('Desactívalo para consultar tu placa.'),
              value: _demo,
              onChanged: (v) => setState(() => _demo = v),
            ),
            if (!kReleaseMode) ...[
              Wrap(
                spacing: 8,
                children: [
                  OutlinedButton.icon(
                    icon: const Icon(Icons.computer),
                    label: const Text('Emulador + GPS USB'),
                    onPressed: () => setState(() {
                      _demo = false;
                      _url.text = 'http://10.0.2.2:8080';
                      _device.text = 'esp32-001';
                    }),
                  ),
                  OutlinedButton.icon(
                    icon: const Icon(Icons.usb),
                    label: const Text('Teléfono por USB'),
                    onPressed: () => setState(() {
                      _demo = false;
                      _url.text = 'http://127.0.0.1:8080';
                      _device.text = 'esp32-001';
                    }),
                  ),
                ],
              ),
              const Text(
                'Abre Iniciar Rastreador en la PC y copia el token de la pestaña '
                'App móvil / SIM: token NUBE para internet o LOCAL para USB. '
                'Para el teléfono, ejecuta Instalar en teléfono. '
                'La conexión local necesita la PC encendida.',
                style: TextStyle(fontSize: 12),
              ),
              const SizedBox(height: 14),
            ],
            TextFormField(
              controller: _alias,
              decoration: const InputDecoration(
                labelText: 'Nombre del dispositivo',
                prefixIcon: Icon(Icons.label_outline),
              ),
              textCapitalization: TextCapitalization.sentences,
              maxLength: 80,
              validator: (v) =>
                  v == null || v.trim().isEmpty ? 'Escribe un nombre' : null,
            ),
            const SizedBox(height: 12),
            TextFormField(
              controller: _url,
              keyboardType: TextInputType.url,
              autocorrect: false,
              decoration: const InputDecoration(
                labelText: 'URL del servidor',
                hintText: 'https://gps.tudominio.com',
                prefixIcon: Icon(Icons.cloud_outlined),
              ),
              validator: (v) {
                final text = v?.trim() ?? '';
                if (_demo && text.isEmpty) return null;
                final uri = Uri.tryParse(text);
                return uri == null ||
                        !['https', 'http'].contains(uri.scheme) ||
                        uri.host.isEmpty
                    ? 'Escribe una URL completa'
                    : null;
              },
            ),
            const SizedBox(height: 14),
            TextFormField(
              controller: _device,
              autocorrect: false,
              decoration: const InputDecoration(
                labelText: 'Identificador de la placa',
                hintText: 'esp32-001',
                prefixIcon: Icon(Icons.memory_rounded),
              ),
              validator: (v) =>
                  RegExp(r'^[a-zA-Z0-9][a-zA-Z0-9_-]{0,63}$')
                      .hasMatch(v?.trim() ?? '')
                  ? null
                  : 'Usa letras, números, guiones o guion bajo',
            ),
            const SizedBox(height: 14),
            TextFormField(
              controller: _token,
              obscureText: !_visible,
              autocorrect: false,
              enableSuggestions: false,
              decoration: InputDecoration(
                labelText: 'Clave de lectura',
                prefixIcon: const Icon(Icons.key_rounded),
                suffixIcon: IconButton(
                  tooltip: _visible ? 'Ocultar clave' : 'Mostrar clave',
                  onPressed: () => setState(() => _visible = !_visible),
                  icon: Icon(
                    _visible
                        ? Icons.visibility_off_outlined
                        : Icons.visibility_outlined,
                  ),
                ),
              ),
              validator: (v) => !_demo && (v?.trim().isEmpty ?? true)
                  ? 'Escribe el token de consulta del servidor'
                  : null,
            ),
            const SizedBox(height: 10),
            const Text(
              'Usa HTTPS en internet. HTTP solo para pruebas locales de desarrollo. No pegues aquí el token de envío de la placa.',
              style: TextStyle(fontSize: 12),
            ),
            const SizedBox(height: 18),
            FilledButton.icon(
              onPressed: _saving ? null : _submit,
              icon: const Icon(Icons.link_rounded),
              label: Text(_saving ? 'Conectando…' : 'Guardar y conectar'),
            ),
          ],
        ),
      ),
    ),
  );
}

String _coordinates(GpsPosition point) =>
    '${point.latitude.toStringAsFixed(6)}, ${point.longitude.toStringAsFixed(6)}';

String _positionTime(DateTime date) {
  final local = date.toLocal();
  final sameYear = local.year == DateTime.now().year;
  return DateFormat(sameYear ? 'dd/MM · HH:mm' : 'dd/MM/yyyy · HH:mm')
      .format(local);
}

String _date(DateTime date) =>
    DateFormat('dd/MM/yyyy · HH:mm:ss').format(date.toLocal());
void _message(BuildContext context, String text) =>
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));
Future<void> _copy(BuildContext context, String value, String message) async {
  await Clipboard.setData(ClipboardData(text: value));
  if (context.mounted) _message(context, message);
}

Future<void> _openMaps(BuildContext context, GpsPosition p) async {
  try {
    final opened = await launchUrl(
      Uri.https('www.google.com', '/maps/dir/', {
        'api': '1',
        'destination': '${p.latitude},${p.longitude}',
      }),
      mode: LaunchMode.externalApplication,
    );
    if (!opened && context.mounted) {
      _message(context, 'No se pudo abrir la aplicación de mapas.');
    }
  } catch (_) {
    if (context.mounted) {
      _message(context, 'No se pudo abrir la aplicación de mapas.');
    }
  }
}

void _positionDetail(
  BuildContext context,
  GpsPosition p,
) => showModalBottomSheet<void>(
  context: context,
  showDragHandle: true,
  isScrollControlled: true,
  builder: (context) => SafeArea(
    child: SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(24, 4, 24, 24),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            'Detalle de ubicación',
            style: Theme.of(context).textTheme.titleLarge,
          ),
          const SizedBox(height: 16),
          Text(_date(p.recordedAt)),
          const SizedBox(height: 8),
          SelectableText(
            '${p.latitude.toStringAsFixed(6)}, ${p.longitude.toStringAsFixed(6)}',
          ),
          const SizedBox(height: 8),
          Text('Velocidad: ${p.speedKmh.toStringAsFixed(1)} km/h'),
          Text(
            'Altitud: ${p.altitudeM?.toStringAsFixed(0) ?? '—'} m · Satélites: ${p.satellites ?? '—'}',
          ),
          const SizedBox(height: 20),
          FilledButton.icon(
            onPressed: () => _openMaps(context, p),
            icon: const Icon(Icons.directions_outlined),
            label: const Text('Cómo llegar'),
          ),
          TextButton.icon(
            onPressed: () => _copy(
              context,
              'https://www.google.com/maps/search/?api=1&query=${p.latitude},${p.longitude}',
              'Enlace de ubicación copiado',
            ),
            icon: const Icon(Icons.copy_rounded),
            label: const Text('Copiar enlace de ubicación'),
          ),
        ],
      ),
    ),
  ),
);

class _ReportingRateCard extends StatefulWidget {
  const _ReportingRateCard({super.key, required this.controller});
  final TrackerController controller;

  @override
  State<_ReportingRateCard> createState() => _ReportingRateCardState();
}

class _ReportingRateCardState extends State<_ReportingRateCard> {
  static const rates = [30, 60, 120, 300];
  ReportingState? _state;
  ReportingSettings? _draft;
  bool _busy = false, _error = false;
  int _request = 0;
  Timer? _poll;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _poll?.cancel();
    super.dispose();
  }

  void _watch() {
    _poll?.cancel();
    final state = _state;
    if (state != null &&
        _draft == state.desired &&
        (!state.confirmed || state.supportsPerformance || state.supportsLed)) {
      _poll = Timer(Duration(seconds: state.confirmed ? 15 : 5), () {
        if (!mounted) return;
        final lifecycle = WidgetsBinding.instance.lifecycleState;
        if (lifecycle == null || lifecycle == AppLifecycleState.resumed) {
          _load(quiet: true);
        } else {
          _watch();
        }
      });
    }
  }

  Future<void> _load({ReportingSettings? change, bool quiet = false}) async {
    if (!mounted || _busy) return;
    final request = ++_request;
    _poll?.cancel();
    final draftBefore = _draft;
    if (!quiet) {
      setState(() {
        _busy = true;
        _error = false;
      });
    }
    try {
      final state = await widget.controller.reportingRate(
        change: change,
        includeModes: _state?.supportsModes != false,
        includePerformance: _state?.supportsPerformance == true,
        includeLed: _state?.supportsLed == true,
      );
      if (!mounted || request != _request) return;
      setState(() {
        if (!quiet || _draft == draftBefore) {
          if (_draft == _state?.desired || change != null || _draft == null) {
            _draft = state.desired;
          }
          _state = state;
        }
      });
    } catch (_) {
      if (mounted && request == _request && !quiet) {
        setState(() => _error = true);
      }
    } finally {
      if (mounted && request == _request) {
        if (!quiet) setState(() => _busy = false);
        _watch();
      }
    }
  }

  void _edit(ReportingSettings value) {
    setState(() {
      _draft = value;
      _error = false;
    });
    _watch();
  }

  String _label(int s) => s < 60 ? '$s s' : '${s ~/ 60} min';

  String _trafficLabel(int? bytes) {
    if (bytes == null) return 'Aún no hay medición de datos';
    final value = NumberFormat('0.######', 'es_MX').format(bytes / 1000000);
    return '$value MB acumulados';
  }

  String _requestLabel(int? count) {
    if (count == null) return 'Aún no hay conteo de peticiones';
    final value = NumberFormat.decimalPattern('es_MX').format(count);
    return count == 1 ? '1 petición HTTPS' : '$value peticiones HTTPS';
  }

  @override
  Widget build(BuildContext context) {
    final draft = _draft;
    final state = _state;
    final dirty = draft != null && draft != state?.desired;
    final status = _busy
        ? 'Sincronizando…'
        : _error
        ? 'No se pudo sincronizar. Intenta de nuevo.'
        : dirty
        ? 'Cambios sin guardar'
        : state == null
        ? 'Sin información'
        : state.confirmed
        ? 'Aplicado en el rastreador'
        : !state.supportsModes
        ? 'Pendiente de confirmar por el rastreador'
        : state.deviceOnline == true
        ? 'Enviado. Esperando confirmación (hasta un minuto normalmente).'
        : state.deviceOnline == false
        ? 'Se aplicará cuando el rastreador vuelva a conectarse.'
        : 'En espera de confirmación';
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('Ahorro de datos'),
          subtitle: const Text('Frecuencia de envío GPS'),
          trailing: IconButton(
            tooltip: 'Actualizar estado',
            onPressed: _busy ? null : () => _load(),
            icon: const Icon(Icons.refresh),
          ),
        ),
        if (draft != null) ...[
          Wrap(
            spacing: 8,
            children: [
              for (final rate in rates)
                ChoiceChip(
                  label: Text(_label(rate)),
                  selected: draft.seconds == rate,
                  onSelected: _busy
                      ? null
                      : (selected) {
                          if (selected) {
                            _edit((
                              seconds: rate,
                              stationary: draft.stationary,
                              onChange: draft.onChange,
                              performance: draft.performance,
                              led: draft.led,
                            ));
                          }
                        },
                ),
            ],
          ),
          if (state?.supportsModes == true) ...[
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('Enviar aunque esté quieto'),
              value: draft.stationary,
              onChanged: _busy
                  ? null
                  : (value) => _edit((
                      seconds: draft.seconds,
                      stationary: value,
                      onChange: draft.onChange,
                      performance: draft.performance,
                      led: draft.led,
                    )),
            ),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('Enviar cuando cambie la posición'),
              value: draft.onChange,
              onChanged: _busy
                  ? null
                  : (value) => _edit((
                      seconds: draft.seconds,
                      stationary: draft.stationary,
                      onChange: value,
                      performance: draft.performance,
                      led: draft.led,
                    )),
            ),
            Text(
              draft.stationary || draft.onChange || draft.performance
                  ? 'Estos modos pueden usar más datos y batería.'
                  : 'Modo inteligente: reduce envíos cuando está quieto.',
            ),
            const SizedBox(height: 10),
          ],
          if (state?.supportsPerformance == true)
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('Rendimiento'),
              subtitle: const Text(
                'Envía cada posición GPS nueva y válida, sin esperar el intervalo. Usa más datos y batería.',
              ),
              value: draft.performance,
              onChanged: _busy
                  ? null
                  : (value) => _edit((
                      seconds: draft.seconds,
                      stationary: draft.stationary,
                      onChange: draft.onChange,
                      performance: value,
                      led: draft.led,
                    )),
            ),
          if (state?.supportsLed == true)
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('Luz de la placa'),
              subtitle: const Text('Solo controla el LED azul de la LilyGO.'),
              value: draft.led,
              onChanged: _busy
                  ? null
                  : (value) => _edit((
                      seconds: draft.seconds,
                      stationary: draft.stationary,
                      onChange: draft.onChange,
                      performance: draft.performance,
                      led: value,
                    )),
            ),
        ],
        Text(status),
        if (dirty) ...[
          const SizedBox(height: 8),
          FilledButton(
            onPressed: _busy ? null : () => _load(change: draft),
            child: const Text('Guardar cambios'),
          ),
        ],
        if (state?.supportsPerformance == true ||
            state?.supportsLed == true ||
            state?.trafficBytes != null ||
            state?.trafficRequests != null) ...[
          const Divider(height: 24),
          const Text(
            'Consumo LTE del rastreador',
            style: TextStyle(fontWeight: FontWeight.w700),
          ),
          Text(_trafficLabel(state?.trafficBytes)),
          Text(_requestLabel(state?.trafficRequests)),
          const Text(
            'Los MB estiman el tráfico HTTPS; no son el saldo de tu plan.',
          ),
        ],
      ],
    );
  }
}
