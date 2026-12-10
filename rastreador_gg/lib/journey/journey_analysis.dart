import 'dart:math' as math;

import '../models/gps_position.dart';

/// Una coordenada de la ruta de referencia, independiente del proveedor de mapa.
class RoutePoint {
  const RoutePoint(this.latitude, this.longitude);

  final double latitude;
  final double longitude;

  factory RoutePoint.fromJson(Map<String, dynamic> json) {
    final point = RoutePoint(
      _finiteNumber(json['latitude'], 'latitude'),
      _finiteNumber(json['longitude'], 'longitude'),
    );
    point._validate();
    return point;
  }

  Map<String, dynamic> toJson() {
    _validate();
    return {'latitude': latitude, 'longitude': longitude};
  }

  void _validate() {
    if (!latitude.isFinite ||
        !longitude.isFinite ||
        latitude < -90 ||
        latitude > 90 ||
        longitude < -180 ||
        longitude > 180) {
      throw const FormatException('La coordenada de la ruta es inválida.');
    }
  }
}

/// Parámetros locales de una sesión de Ruta acompañada.
///
/// La referencia es una polilínea guardada por el usuario. No implica que
/// exista una carretera, un itinerario calculado o una garantía de precisión.
class JourneyPlan {
  JourneyPlan({
    required String name,
    required List<RoutePoint> reference,
    required DateTime createdAt,
    this.corridorMeters = 150,
    this.stopMinutes = 5,
    this.silenceMinutes = 3,
  }) : name = name.trim(),
       reference = List.unmodifiable(reference),
       createdAt = createdAt.toUtc() {
    if (this.name.isEmpty || this.name.length > 60) {
      throw const FormatException('El nombre debe tener de 1 a 60 caracteres.');
    }
    if (reference.length < 2 || reference.length > 1000) {
      throw const FormatException('La ruta debe tener de 2 a 1000 puntos.');
    }
    for (final point in reference) {
      point._validate();
    }
    if (!reference
        .skip(1)
        .any((p) => _angularDistance(reference.first, p) > 0)) {
      throw const FormatException('La ruta necesita dos puntos distintos.');
    }
    if (!corridorMeters.isFinite ||
        corridorMeters < 50 ||
        corridorMeters > 2000) {
      throw const FormatException('El margen debe estar entre 50 y 2000 m.');
    }
    if (stopMinutes < 1 || stopMinutes > 60) {
      throw const FormatException('La parada debe estar entre 1 y 60 minutos.');
    }
    if (silenceMinutes < 1 || silenceMinutes > 30) {
      throw const FormatException('La espera debe estar entre 1 y 30 minutos.');
    }
  }

  final String name;
  final List<RoutePoint> reference;
  final double corridorMeters;
  final int stopMinutes;
  final int silenceMinutes;
  final DateTime createdAt;

  factory JourneyPlan.fromJson(Map<String, dynamic> json) {
    final name = json['name'];
    final reference = json['reference'];
    if (name is! String || reference is! List) {
      throw const FormatException('La ruta guardada es inválida.');
    }
    final points = <RoutePoint>[];
    for (final value in reference) {
      if (value is! Map<String, dynamic>) {
        throw const FormatException(
          'La ruta contiene una coordenada inválida.',
        );
      }
      points.add(RoutePoint.fromJson(value));
    }
    return JourneyPlan(
      name: name,
      reference: points,
      createdAt: parseUtcTimestamp(json['created_at']),
      corridorMeters: json.containsKey('corridor_meters')
          ? _finiteNumber(json['corridor_meters'], 'corridor_meters')
          : 150,
      stopMinutes: json.containsKey('stop_minutes')
          ? _integer(json['stop_minutes'], 'stop_minutes')
          : 5,
      silenceMinutes: json.containsKey('silence_minutes')
          ? _integer(json['silence_minutes'], 'silence_minutes')
          : 3,
    );
  }

  Map<String, dynamic> toJson() => {
    'name': name,
    'reference': reference.map((point) => point.toJson()).toList(),
    'created_at': createdAt.toIso8601String(),
    'corridor_meters': corridorMeters,
    'stop_minutes': stopMinutes,
    'silence_minutes': silenceMinutes,
  };
}

enum JourneyStatus { waiting, following, deviated, stopped, noSignal }

enum JourneyEventKind { deviation, stop, signalGap, resumed }

class JourneyEvent {
  const JourneyEvent({
    required this.kind,
    required this.occurredAt,
    required this.description,
  });

  final JourneyEventKind kind;
  final DateTime occurredAt;
  final String description;
}

class JourneyReport {
  const JourneyReport({
    required this.status,
    required this.headline,
    required this.detail,
    this.distanceFromRouteMeters,
    this.progressPercent,
    this.stationaryFor,
    this.latest,
    this.events = const [],
  });

  final JourneyStatus status;
  final String headline;
  final String detail;
  final double? distanceFromRouteMeters;
  final double? progressPercent;
  final Duration? stationaryFor;
  final GpsPosition? latest;
  final List<JourneyEvent> events;
}

/// Evalúa únicamente las lecturas de esta sesión. No modifica ni envía datos.
///
/// Dos lecturas consecutivas fuera del margen confirman un desvío. Una falta
/// de datos corta esa confirmación y la ventana de parada. El tiempo detenido
/// se mide entre lecturas recibidas; el reloj por sí solo nunca lo aumenta.
JourneyReport analyzeJourney({
  required JourneyPlan plan,
  required List<GpsPosition> positions,
  required DateTime now,
  required DateTime startedAt,
}) {
  final currentTime = now.toUtc();
  final sessionStart = startedAt.toUtc();
  final silence = Duration(minutes: plan.silenceMinutes);
  final stopThreshold = Duration(minutes: plan.stopMinutes);
  final latestAllowed = currentTime.add(const Duration(seconds: 30));
  final ordered =
      positions
          .where(
            (position) =>
                !position.recordedAt.isBefore(sessionStart) &&
                !position.recordedAt.isAfter(latestAllowed),
          )
          .toList()
        ..sort((a, b) {
          final byDate = a.recordedAt.compareTo(b.recordedAt);
          return byDate != 0 ? byDate : a.id.compareTo(b.id);
        });

  // Una marca de tiempo repetida no equivale a una segunda observación.
  final fixes = <GpsPosition>[];
  for (final position in ordered) {
    if (fixes.isNotEmpty && fixes.last.recordedAt == position.recordedAt) {
      fixes[fixes.length - 1] = position;
    } else {
      fixes.add(position);
    }
  }

  final route = _RouteGeometry(plan.reference);
  final events = <JourneyEvent>[];
  GpsPosition? previous;
  GpsPosition? anchor;
  DateTime? stationaryStart;
  Duration? stationaryFor;
  var consecutiveOutside = 0;
  var status = JourneyStatus.following;
  _Projection? projection;

  void addEvent(JourneyEventKind kind, DateTime date, String description) {
    if (events.isNotEmpty &&
        events.last.kind == kind &&
        events.last.occurredAt == date) {
      return;
    }
    events.add(
      JourneyEvent(kind: kind, occurredAt: date, description: description),
    );
  }

  for (final position in fixes) {
    final lastTime = previous?.recordedAt ?? sessionStart;
    if (position.recordedAt.difference(lastTime) > silence) {
      addEvent(
        JourneyEventKind.signalGap,
        lastTime.add(silence),
        'Se interrumpió la recepción de ubicaciones.',
      );
      addEvent(
        JourneyEventKind.resumed,
        position.recordedAt,
        'Se reanudó la recepción de ubicaciones.',
      );
      consecutiveOutside = 0;
      anchor = null;
      stationaryStart = null;
      stationaryFor = null;
      status = JourneyStatus.following;
    }

    final point = RoutePoint(position.latitude, position.longitude);
    projection = route.project(point);
    consecutiveOutside = projection.distanceMeters > plan.corridorMeters
        ? consecutiveOutside + 1
        : 0;

    if (position.speedKmh > 2) {
      anchor = null;
      stationaryStart = null;
      stationaryFor = null;
    } else {
      if (anchor == null || distanceMeters(anchor, position) > 30) {
        anchor = position;
        stationaryStart = position.recordedAt;
      }
      stationaryFor = position.recordedAt.difference(stationaryStart!);
    }

    final nextStatus = consecutiveOutside >= 2
        ? JourneyStatus.deviated
        : stationaryFor != null && stationaryFor >= stopThreshold
        ? JourneyStatus.stopped
        : JourneyStatus.following;
    if (nextStatus != status) {
      switch (nextStatus) {
        case JourneyStatus.deviated:
          addEvent(
            JourneyEventKind.deviation,
            position.recordedAt,
            'Dos lecturas consecutivas quedaron fuera del margen de la ruta.',
          );
        case JourneyStatus.stopped:
          addEvent(
            JourneyEventKind.stop,
            position.recordedAt,
            'Las lecturas indican una parada de al menos ${plan.stopMinutes} min.',
          );
        case JourneyStatus.following:
          addEvent(
            JourneyEventKind.resumed,
            position.recordedAt,
            status == JourneyStatus.deviated
                ? 'El dispositivo volvió al margen de la ruta.'
                : 'El dispositivo reanudó el recorrido.',
          );
        case JourneyStatus.waiting:
        case JourneyStatus.noSignal:
          break;
      }
    }
    status = nextStatus;
    previous = position;
  }

  final lastTime = previous?.recordedAt ?? sessionStart;
  final silent = currentTime.difference(lastTime) > silence;
  if (silent) {
    status = JourneyStatus.noSignal;
    addEvent(
      JourneyEventKind.signalGap,
      lastTime.add(silence),
      'Se interrumpió la recepción de ubicaciones.',
    );
  } else if (fixes.isEmpty) {
    status = JourneyStatus.waiting;
  }
  final compactEvents = events.length > 30
      ? events.sublist(events.length - 30)
      : events;
  final (headline, detail) = switch (status) {
    JourneyStatus.waiting => (
      'Esperando ubicación',
      'La sesión espera una lectura nueva del dispositivo.',
    ),
    JourneyStatus.following when consecutiveOutside == 1 => (
      'Recorrido en curso',
      'Una lectura quedó fuera del margen; desvío por confirmar.',
    ),
    JourneyStatus.following => (
      'Dentro de la ruta',
      'Las últimas lecturas siguen el margen de la ruta guardada.',
    ),
    JourneyStatus.deviated => (
      'Desvío detectado',
      'Dos lecturas consecutivas están fuera del margen configurado.',
    ),
    JourneyStatus.stopped => (
      'Parada detectada',
      'Hay al menos ${plan.stopMinutes} min de lecturas a baja velocidad en la misma zona.',
    ),
    JourneyStatus.noSignal => (
      'Sin lecturas recientes',
      previous == null
          ? 'No llegaron ubicaciones desde que activaste la ruta.'
          : 'Han pasado más de ${plan.silenceMinutes} min desde la última ubicación.',
    ),
  };
  return JourneyReport(
    status: status,
    headline: headline,
    detail: detail,
    distanceFromRouteMeters: projection?.distanceMeters,
    progressPercent: projection?.progressPercent,
    stationaryFor: stationaryFor,
    latest: previous,
    events: List.unmodifiable(compactEvents),
  );
}

const _earthRadius = 6371008.8;
const _radians = math.pi / 180;

double _finiteNumber(dynamic value, String name) {
  if (value is! num || !value.isFinite) {
    throw FormatException('El campo $name debe ser un número finito.');
  }
  return value.toDouble();
}

int _integer(dynamic value, String name) {
  if (value is! int) {
    throw FormatException('El campo $name debe ser un entero.');
  }
  return value;
}

double _wrappedRadians(double degrees) {
  final radians = degrees * _radians;
  return (radians + math.pi) % (2 * math.pi) - math.pi;
}

double _angularDistance(RoutePoint a, RoutePoint b) {
  final latitudeDelta = (b.latitude - a.latitude) * _radians;
  final longitudeDelta = _wrappedRadians(b.longitude - a.longitude);
  final haversine =
      math.pow(math.sin(latitudeDelta / 2), 2) +
      math.cos(a.latitude * _radians) *
          math.cos(b.latitude * _radians) *
          math.pow(math.sin(longitudeDelta / 2), 2);
  return 2 * math.asin(math.sqrt(haversine.clamp(0.0, 1.0)));
}

double _bearing(RoutePoint a, RoutePoint b) {
  final longitudeDelta = _wrappedRadians(b.longitude - a.longitude);
  final latitudeA = a.latitude * _radians;
  final latitudeB = b.latitude * _radians;
  return math.atan2(
    math.sin(longitudeDelta) * math.cos(latitudeB),
    math.cos(latitudeA) * math.sin(latitudeB) -
        math.sin(latitudeA) * math.cos(latitudeB) * math.cos(longitudeDelta),
  );
}

class _Projection {
  const _Projection(this.distanceMeters, this.progressPercent);

  final double distanceMeters;
  final double progressPercent;
}

class _RouteGeometry {
  _RouteGeometry(this.points) {
    for (var index = 1; index < points.length; index++) {
      final length = _angularDistance(points[index - 1], points[index]);
      lengths.add(length);
      totalLength += length;
    }
  }

  final List<RoutePoint> points;
  final List<double> lengths = [];
  double totalLength = 0;

  // Proyección sobre cada arco de círculo máximo, incluido el antimeridiano.
  // Los extremos también participan: una posición más allá del destino no
  // queda dentro del margen por estar en la prolongación de una recta.
  _Projection project(RoutePoint point) {
    var nearestDistance = double.infinity;
    var nearestAlong = 0.0;
    var accumulated = 0.0;
    for (var index = 0; index < lengths.length; index++) {
      final a = points[index];
      final b = points[index + 1];
      final segmentLength = lengths[index];
      final fromStart = _angularDistance(a, point);
      var distance = fromStart;
      var along = 0.0;
      if (segmentLength > 0) {
        final angle = _bearing(a, point) - _bearing(a, b);
        final projected = math.atan2(
          math.sin(fromStart) * math.cos(angle),
          math.cos(fromStart),
        );
        if (projected >= 0 && projected <= segmentLength) {
          distance = math
              .asin((math.sin(fromStart) * math.sin(angle)).clamp(-1.0, 1.0))
              .abs();
          along = projected;
        } else if (projected > segmentLength) {
          distance = _angularDistance(b, point);
          along = segmentLength;
        }
      }
      if (distance < nearestDistance) {
        nearestDistance = distance;
        nearestAlong = accumulated + along;
      }
      accumulated += segmentLength;
    }
    return _Projection(
      nearestDistance * _earthRadius,
      (100 * nearestAlong / totalLength).clamp(0.0, 100.0),
    );
  }
}
