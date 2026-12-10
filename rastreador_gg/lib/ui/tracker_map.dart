import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:latlong2/latlong.dart';
import 'package:url_launcher/url_launcher.dart';

import '../models/app_settings.dart';
import '../models/gps_position.dart';

class TrackerMap extends StatefulWidget {
  const TrackerMap({
    super.key,
    required this.positions,
    required this.settings,
    this.referenceRoute = const [],
  });
  final List<GpsPosition> positions;
  final AppSettings settings;
  final List<LatLng> referenceRoute;
  @override
  State<TrackerMap> createState() => _TrackerMapState();
}

class _TrackerMapState extends State<TrackerMap> {
  final _map = MapController();
  bool _ready = false;
  bool _tileError = false;
  int _tileRetry = 0;
  LatLng get _center => widget.positions.isEmpty
      ? const LatLng(19.4326, -99.1332)
      : LatLng(widget.positions.last.latitude, widget.positions.last.longitude);
  @override
  void didUpdateWidget(covariant TrackerMap oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (_ready &&
        widget.settings.followDevice &&
        widget.positions.isNotEmpty &&
        (oldWidget.positions.isEmpty ||
            oldWidget.positions.last != widget.positions.last)) {
      _map.move(_center, _map.camera.zoom);
    }
  }

  @override
  void dispose() {
    _map.dispose();
    super.dispose();
  }

  void _fit() {
    if (!_ready) return;
    final coordinates = [
      ...widget.referenceRoute,
      ...widget.positions.map((p) => LatLng(p.latitude, p.longitude)),
    ];
    if (coordinates.length < 2) {
      _map.move(_center, 15);
      return;
    }
    _map.fitCamera(
      CameraFit.coordinates(
        coordinates: coordinates,
        padding: const EdgeInsets.all(48),
        maxZoom: 16,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final color = Theme.of(context).colorScheme.primary;
    return ClipRRect(
      borderRadius: BorderRadius.circular(16),
      child: SizedBox(
        height: 340,
        child: Stack(
          children: [
            Semantics(
              label: 'Mapa interactivo del rastreador. Las coordenadas también están disponibles debajo del mapa.',
              child: FlutterMap(
                mapController: _map,
                options: MapOptions(
                  initialCenter: _center,
                  initialZoom: 14.5,
                  onMapReady: () {
                    _ready = true;
                    _fit();
                  },
                  interactionOptions: const InteractionOptions(
                    flags: InteractiveFlag.all & ~InteractiveFlag.rotate,
                  ),
                ),
                children: [
                  TileLayer(
                    key: ValueKey(_tileRetry),
                    urlTemplate:
                        'https://tile.openstreetmap.org/{z}/{x}/{y}.png',
                    userAgentPackageName: 'mx.rutaesp32.ruta_esp32',
                    maxZoom: 19,
                    errorTileCallback: (_, _, _) {
                      if (!_tileError && mounted) {
                        WidgetsBinding.instance.addPostFrameCallback((_) {
                          if (mounted) setState(() => _tileError = true);
                        });
                      }
                    },
                  ),
                  if (widget.settings.geofenceEnabled &&
                      widget.settings.geofenceLatitude != null &&
                      widget.settings.geofenceLongitude != null)
                    CircleLayer(
                      circles: [
                        CircleMarker(
                          point: LatLng(
                            widget.settings.geofenceLatitude!,
                            widget.settings.geofenceLongitude!,
                          ),
                          radius: widget.settings.geofenceRadiusM,
                          useRadiusInMeter: true,
                          color: color.withValues(alpha: .12),
                          borderColor: color,
                          borderStrokeWidth: 2,
                        ),
                      ],
                    ),
                  if (widget.referenceRoute.length > 1)
                    PolylineLayer(
                      polylines: [
                        Polyline(
                          points: widget.referenceRoute,
                          color: Theme.of(context).colorScheme.secondary,
                          strokeWidth: 5,
                          pattern: StrokePattern.dashed(segments: [10, 7]),
                        ),
                      ],
                    ),
                  if (widget.settings.showTrail && widget.positions.length > 1)
                    PolylineLayer(
                      polylines: [
                        Polyline(
                          points: widget.positions
                              .map((p) => LatLng(p.latitude, p.longitude))
                              .toList(),
                          color: color,
                          strokeWidth: 5,
                          borderColor: Colors.white,
                          borderStrokeWidth: 2,
                        ),
                      ],
                    ),
                  if (widget.positions.isNotEmpty)
                    MarkerLayer(
                      markers: [
                        Marker(
                          point: LatLng(
                            widget.positions.first.latitude,
                            widget.positions.first.longitude,
                          ),
                          width: 18,
                          height: 18,
                          child: DecoratedBox(
                            decoration: BoxDecoration(
                              color: Colors.white,
                              shape: BoxShape.circle,
                              border: Border.all(color: color, width: 4),
                            ),
                          ),
                        ),
                        Marker(
                          point: _center,
                          width: 52,
                          height: 52,
                          child: Container(
                            decoration: BoxDecoration(
                              color: color.withValues(alpha: .2),
                              shape: BoxShape.circle,
                            ),
                            padding: const EdgeInsets.all(7),
                            child: Container(
                              decoration: BoxDecoration(
                                color: color,
                                shape: BoxShape.circle,
                                border: Border.all(
                                  color: Colors.white,
                                  width: 3,
                                ),
                              ),
                              child: const Icon(
                                Icons.navigation_rounded,
                                color: Colors.white,
                                size: 22,
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                ],
              ),
            ),
            if (widget.positions.isEmpty)
              Center(
                child: Container(
                  constraints: const BoxConstraints(maxWidth: 220),
                  padding: const EdgeInsets.all(16),
                  decoration: BoxDecoration(
                    color: Theme.of(context).colorScheme.surface,
                    borderRadius: BorderRadius.circular(14),
                  ),
                  child: const Text(
                    'No hay posiciones en el período seleccionado.',
                    textAlign: TextAlign.center,
                  ),
                ),
              ),
            if (!widget.settings.demoMode)
              Positioned(
                top: 12,
                left: 12,
                child: _mapLabel(context, 'UBICACIÓN GPS'),
              ),
            Positioned(
              right: 12,
              bottom: 38,
              child: Column(
                children: [
                  _button('Acercar mapa', Icons.add, () {
                    if (_ready) {
                      _map.move(
                        _map.camera.center,
                        (_map.camera.zoom + 1).clamp(2, 19),
                      );
                    }
                  }),
                  _button('Alejar mapa', Icons.remove, () {
                    if (_ready) {
                      _map.move(
                        _map.camera.center,
                        (_map.camera.zoom - 1).clamp(2, 19),
                      );
                    }
                  }),
                  _button('Ver recorrido completo', Icons.route_rounded, _fit),
                  _button('Centrar rastreador', Icons.my_location_rounded, () {
                    if (_ready) _map.move(_center, 16);
                  }),
                ],
              ),
            ),
            if (_tileError)
              Positioned(
                left: 12,
                right: 76,
                bottom: 38,
                child: Semantics(
                  button: true,
                  label: 'Reintentar imágenes del mapa',
                  child: InkWell(
                    onTap: () => setState(() {
                      _tileError = false;
                      _tileRetry++;
                    }),
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(minHeight: 48),
                      child: _mapLabel(
                        context,
                        'Falló parte del mapa. Toca para reintentar.',
                      ),
                    ),
                  ),
                ),
              ),
            Positioned(
              bottom: 0,
              left: 0,
              child: Material(
                color: Theme.of(context).colorScheme.surface
                    .withValues(alpha: .92),
                child: InkWell(
                  onTap: () => launchUrl(
                    Uri.parse('https://www.openstreetmap.org/copyright'),
                  ),
                  child: const Padding(
                    padding: EdgeInsets.symmetric(horizontal: 9, vertical: 5),
                    child: Text(
                      '© OpenStreetMap contributors',
                      style: TextStyle(fontSize: 11),
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _button(String label, IconData icon, VoidCallback onTap) => Padding(
    padding: const EdgeInsets.only(top: 5),
    child: Material(
      color: Theme.of(context).colorScheme.surface,
      borderRadius: BorderRadius.circular(14),
      elevation: 2,
      child: IconButton(tooltip: label, onPressed: onTap, icon: Icon(icon)),
    ),
  );
  Widget _mapLabel(BuildContext context, String value) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
    decoration: BoxDecoration(
      color: Theme.of(context).colorScheme.surface.withValues(alpha: .95),
      borderRadius: BorderRadius.circular(12),
    ),
    child: Text(
      value,
      style: const TextStyle(
        fontSize: 10,
        fontWeight: FontWeight.w800,
        letterSpacing: .7,
      ),
    ),
  );
}
