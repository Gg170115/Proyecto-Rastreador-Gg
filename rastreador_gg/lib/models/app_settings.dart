import '../config/prototype.dart';

const _unchanged = Object();

class AppSettings {
  const AppSettings({
    this.apiUrl = prototypeApiUrl,
    this.deviceId = 'esp32-001',
    this.alias = 'Mi rastreador',
    this.accountUsername = '',
    this.demoMode = true,
    this.pollSeconds = 15,
    this.theme = 'system',
    this.highContrast = false,
    this.largeText = false,
    this.reduceMotion = false,
    this.showTrail = true,
    this.followDevice = true,
    this.geofenceEnabled = false,
    this.geofenceLatitude,
    this.geofenceLongitude,
    this.geofenceRadiusM = 500,
  });

  final String apiUrl;
  final String deviceId;
  final String alias;
  final String accountUsername;
  final bool demoMode;
  final int pollSeconds;
  final String theme;
  final bool highContrast;
  final bool largeText;
  final bool reduceMotion;
  final bool showTrail;
  final bool followDevice;
  final bool geofenceEnabled;
  final double? geofenceLatitude;
  final double? geofenceLongitude;
  final double geofenceRadiusM;

  AppSettings copyWith({
    String? apiUrl,
    String? deviceId,
    String? alias,
    String? accountUsername,
    bool? demoMode,
    int? pollSeconds,
    String? theme,
    bool? highContrast,
    bool? largeText,
    bool? reduceMotion,
    bool? showTrail,
    bool? followDevice,
    bool? geofenceEnabled,
    Object? geofenceLatitude = _unchanged,
    Object? geofenceLongitude = _unchanged,
    double? geofenceRadiusM,
  }) => AppSettings(
    apiUrl: apiUrl ?? this.apiUrl,
    deviceId: deviceId ?? this.deviceId,
    alias: alias ?? this.alias,
    accountUsername: accountUsername ?? this.accountUsername,
    demoMode: demoMode ?? this.demoMode,
    pollSeconds: pollSeconds ?? this.pollSeconds,
    theme: theme ?? this.theme,
    highContrast: highContrast ?? this.highContrast,
    largeText: largeText ?? this.largeText,
    reduceMotion: reduceMotion ?? this.reduceMotion,
    showTrail: showTrail ?? this.showTrail,
    followDevice: followDevice ?? this.followDevice,
    geofenceEnabled: geofenceEnabled ?? this.geofenceEnabled,
    geofenceLatitude: identical(geofenceLatitude, _unchanged)
        ? this.geofenceLatitude
        : (geofenceLatitude as num?)?.toDouble(),
    geofenceLongitude: identical(geofenceLongitude, _unchanged)
        ? this.geofenceLongitude
        : (geofenceLongitude as num?)?.toDouble(),
    geofenceRadiusM: geofenceRadiusM ?? this.geofenceRadiusM,
  );

  Map<String, dynamic> toJson() => {
    'apiUrl': apiUrl,
    'deviceId': deviceId,
    'alias': alias,
    'accountUsername': accountUsername,
    'demoMode': demoMode,
    'pollSeconds': pollSeconds,
    'theme': theme,
    'highContrast': highContrast,
    'largeText': largeText,
    'reduceMotion': reduceMotion,
    'showTrail': showTrail,
    'followDevice': followDevice,
    'geofenceEnabled': geofenceEnabled,
    'geofenceLatitude': geofenceLatitude,
    'geofenceLongitude': geofenceLongitude,
    'geofenceRadiusM': geofenceRadiusM,
  };

  factory AppSettings.fromJson(Map<String, dynamic> json) {
    const defaults = AppSettings();
    String string(String key, String fallback, {int maxLength = 200}) {
      final value = json[key] ?? fallback;
      if (value is! String || value.trim().length > maxLength) {
        throw FormatException('La configuración $key es inválida.');
      }
      return value.trim();
    }

    bool boolean(String key, bool fallback) {
      final value = json[key] ?? fallback;
      if (value is! bool) {
        throw FormatException('La configuración $key es inválida.');
      }
      return value;
    }

    double? coordinate(String key, double min, double max) {
      final value = json[key];
      if (value == null) return null;
      if (value is! num || !value.isFinite || value < min || value > max) {
        throw FormatException('La configuración $key está fuera de rango.');
      }
      return value.toDouble();
    }

    var url = string('apiUrl', defaults.apiUrl, maxLength: 2048);
    if (url.isNotEmpty) {
      final uri = Uri.tryParse(url);
      if (uri == null ||
          !['https', 'http'].contains(uri.scheme) ||
          uri.host.isEmpty ||
          uri.userInfo.isNotEmpty ||
          uri.hasQuery ||
          uri.hasFragment) {
        throw const FormatException(
          'La URL debe ser HTTP o HTTPS, sin credenciales ni parámetros.',
        );
      }
      url = url.replaceFirst(RegExp(r'/+$'), '');
    }
    final device = string('deviceId', defaults.deviceId, maxLength: 64);
    final alias = string('alias', defaults.alias, maxLength: 80);
    if (!RegExp(r'^[A-Za-z0-9][A-Za-z0-9_-]{0,63}$').hasMatch(device) ||
        alias.isEmpty) {
      throw const FormatException(
        'Escribe un identificador y un nombre válidos.',
      );
    }
    final poll = json['pollSeconds'] ?? defaults.pollSeconds;
    if (poll is! int || poll < 5 || poll > 300) {
      throw const FormatException('El intervalo debe ser de 5 a 300 segundos.');
    }
    final theme = string('theme', defaults.theme);
    if (!['system', 'light', 'dark'].contains(theme)) {
      throw const FormatException('El tema seleccionado es inválido.');
    }
    final radius = json['geofenceRadiusM'] ?? defaults.geofenceRadiusM;
    if (radius is! num || !radius.isFinite || radius < 50 || radius > 100000) {
      throw const FormatException(
        'El radio debe estar entre 50 y 100000 metros.',
      );
    }
    final latitude = coordinate('geofenceLatitude', -90, 90);
    final longitude = coordinate('geofenceLongitude', -180, 180);
    if ((latitude == null) != (longitude == null)) {
      throw const FormatException('La zona necesita latitud y longitud.');
    }
    final geofence = boolean('geofenceEnabled', defaults.geofenceEnabled);
    if (geofence && latitude == null) {
      throw const FormatException(
        'Selecciona el centro de la zona antes de activarla.',
      );
    }
    return AppSettings(
      apiUrl: url,
      deviceId: device,
      alias: alias,
      accountUsername: string('accountUsername', '', maxLength: 40),
      demoMode: boolean('demoMode', defaults.demoMode),
      pollSeconds: poll,
      theme: theme,
      highContrast: boolean('highContrast', defaults.highContrast),
      largeText: boolean('largeText', defaults.largeText),
      reduceMotion: boolean('reduceMotion', defaults.reduceMotion),
      showTrail: boolean('showTrail', defaults.showTrail),
      followDevice: boolean('followDevice', defaults.followDevice),
      geofenceEnabled: geofence,
      geofenceLatitude: latitude,
      geofenceLongitude: longitude,
      geofenceRadiusM: radius.toDouble(),
    );
  }
}
