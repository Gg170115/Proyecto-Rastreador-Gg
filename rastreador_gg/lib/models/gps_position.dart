import 'dart:math' as math;

/// Una lectura del GPS. Las fechas se conservan siempre en UTC.
class GpsPosition {
  GpsPosition({
    required this.id,
    required this.latitude,
    required this.longitude,
    required DateTime recordedAt,
    required this.speedKmh,
    this.altitudeM,
    this.batteryPercent,
    this.signalDbm,
    this.satellites,
  }) : recordedAt = recordedAt.toUtc() {
    if (id < 0) throw const FormatException('El identificador es inválido.');
    _range(latitude, -90, 90, 'latitude');
    _range(longitude, -180, 180, 'longitude');
    if (!speedKmh.isFinite || speedKmh < 0) {
      throw const FormatException('La velocidad es inválida.');
    }
    if (altitudeM != null && !altitudeM!.isFinite) {
      throw const FormatException('La altitud es inválida.');
    }
    if (batteryPercent != null) {
      _range(batteryPercent!, 0, 100, 'battery_percent');
    }
    if (signalDbm != null) _range(signalDbm!, -200, 0, 'signal_dbm');
    if (satellites != null && satellites! < 0) {
      throw const FormatException('El número de satélites es inválido.');
    }
  }

  final int id;
  final double latitude;
  final double longitude;
  final DateTime recordedAt;
  final double speedKmh;
  final double? altitudeM;
  final double? batteryPercent;
  final double? signalDbm;
  final int? satellites;

  factory GpsPosition.fromJson(Map<String, dynamic> json) {
    final id = json['id'];
    final satellites = json['satellites'];
    if (id is! int || (satellites != null && satellites is! int)) {
      throw const FormatException('Identificador o satélites inválidos.');
    }
    return GpsPosition(
      id: id,
      latitude: _number(json['latitude'], 'latitude'),
      longitude: _number(json['longitude'], 'longitude'),
      recordedAt: parseUtcTimestamp(json['recorded_at']),
      speedKmh: _number(json['speed_kmh'], 'speed_kmh'),
      altitudeM: _optionalNumber(json['altitude_m'], 'altitude_m'),
      batteryPercent: _optionalNumber(
        json['battery_percent'],
        'battery_percent',
      ),
      signalDbm: _optionalNumber(json['signal_dbm'], 'signal_dbm'),
      satellites: satellites as int?,
    );
  }

  Map<String, dynamic> toJson() => {
    'id': id,
    'latitude': latitude,
    'longitude': longitude,
    'recorded_at': recordedAt.toIso8601String(),
    'speed_kmh': speedKmh,
    'altitude_m': altitudeM,
    'battery_percent': batteryPercent,
    'signal_dbm': signalDbm,
    'satellites': satellites,
  };

  static double _number(dynamic value, String name) {
    if (value is! num || !value.isFinite) {
      throw FormatException('El campo $name debe ser un número finito.');
    }
    return value.toDouble();
  }

  static double? _optionalNumber(dynamic value, String name) =>
      value == null ? null : _number(value, name);

  static void _range(double value, double min, double max, String name) {
    if (!value.isFinite || value < min || value > max) {
      throw FormatException('El campo $name está fuera de rango.');
    }
  }
}

/// Exige una fecha ISO 8601 con zona horaria; rechaza fechas normalizadas
/// silenciosamente por DateTime.parse (por ejemplo, 30 de febrero).
DateTime parseUtcTimestamp(dynamic value) {
  if (value is! String) throw const FormatException('Fecha inválida.');
  final match = RegExp(
    r'^(\d{4})-(\d{2})-(\d{2})T(\d{2}):(\d{2}):(\d{2})(?:\.\d{1,9})?(?:[zZ]|([+-])(\d{2}):(\d{2}))$',
  ).firstMatch(value);
  if (match == null) {
    throw const FormatException('La fecha debe incluir su zona horaria.');
  }
  final parts = List.generate(6, (i) => int.parse(match.group(i + 1)!));
  final date = DateTime.utc(parts[0], parts[1], parts[2]);
  if (date.year != parts[0] ||
      date.month != parts[1] ||
      date.day != parts[2] ||
      parts[3] > 23 ||
      parts[4] > 59 ||
      parts[5] > 59 ||
      (match.group(8) != null && int.parse(match.group(8)!) > 23) ||
      (match.group(9) != null && int.parse(match.group(9)!) > 59)) {
    throw const FormatException('Fecha o zona horaria fuera de rango.');
  }
  final result = DateTime.tryParse(value);
  if (result == null) throw const FormatException('Fecha inválida.');
  return result.toUtc();
}

double distanceMeters(GpsPosition a, GpsPosition b) {
  const earthRadius = 6371008.8;
  const radians = math.pi / 180;
  final dLat = (b.latitude - a.latitude) * radians;
  final dLon = (b.longitude - a.longitude) * radians;
  final h =
      math.pow(math.sin(dLat / 2), 2) +
      math.cos(a.latitude * radians) *
          math.cos(b.latitude * radians) *
          math.pow(math.sin(dLon / 2), 2);
  return 2 * earthRadius * math.asin(math.sqrt(h.clamp(0.0, 1.0)));
}

/// Distancia entre muestras consecutivas; no representa una ruta por carretera.
double totalDistanceMeters(Iterable<GpsPosition> positions) {
  GpsPosition? previous;
  var total = 0.0;
  for (final position in positions) {
    if (previous != null) total += distanceMeters(previous, position);
    previous = position;
  }
  return total;
}
