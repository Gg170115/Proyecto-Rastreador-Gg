import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';

import 'data/tracker_controller.dart';
import 'config/prototype.dart';
import 'journey/journey_monitor.dart';
import 'ui/tracker_shell.dart';
import 'ui/login_page.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(
    RastroApp(
      controller: TrackerController(requireLogin: prototypeLoginEnabled),
    ),
  );
}

class RastroApp extends StatefulWidget {
  const RastroApp({super.key, required this.controller});
  final TrackerController controller;
  @override
  State<RastroApp> createState() => _RastroAppState();
}

class _RastroAppState extends State<RastroApp> with WidgetsBindingObserver {
  late final JourneyMonitor _journey;
  late final Listenable _signals;
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _journey = JourneyMonitor(tracker: widget.controller);
    _signals = Listenable.merge([widget.controller, _journey]);
    widget.controller.initialize().then((_) => _journey.initialize());
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    widget.controller.setForeground(state == AppLifecycleState.resumed);
    _journey.setForeground(state == AppLifecycleState.resumed);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _journey.dispose();
    widget.controller.dispose();
    super.dispose();
  }

  ThemeData _theme(Brightness brightness, bool contrast) {
    var scheme = ColorScheme.fromSeed(
      seedColor: const Color(0xFF2563EB),
      brightness: brightness,
      contrastLevel: contrast ? 1 : 0,
    );
    if (!contrast) {
      final dark = brightness == Brightness.dark;
      scheme = scheme.copyWith(
        primary: dark ? const Color(0xFF93B4FF) : const Color(0xFF2563EB),
        onPrimary: dark ? const Color(0xFF10234C) : Colors.white,
        primaryContainer: dark
            ? const Color(0xFF1E3A68)
            : const Color(0xFFEFF6FF),
        onPrimaryContainer: dark
            ? const Color(0xFFDBEAFE)
            : const Color(0xFF1D4ED8),
        secondary: dark ? const Color(0xFFC4B5FD) : const Color(0xFF7C3AED),
        secondaryContainer: dark
            ? const Color(0xFF312448)
            : const Color(0xFFF3E8FF),
        onSecondaryContainer: dark
            ? const Color(0xFFEDE9FE)
            : const Color(0xFF54219E),
        tertiary: dark ? const Color(0xFFF9A8D4) : const Color(0xFFDB2777),
        surface: dark ? const Color(0xFF111827) : Colors.white,
        onSurface: dark ? const Color(0xFFE5E7EB) : const Color(0xFF1F2937),
        onSurfaceVariant: dark
            ? const Color(0xFFB5C2D5)
            : const Color(0xFF596579),
        outlineVariant: dark
            ? const Color(0xFF334155)
            : const Color(0xFFE2E8F0),
      );
    }
    return ThemeData(
      useMaterial3: true,
      colorScheme: scheme,
      scaffoldBackgroundColor: brightness == Brightness.light
          ? const Color(0xFFF8FAFC)
          : const Color(0xFF0F172A),
      focusColor: const Color(0xFFF59E0B),
      visualDensity: VisualDensity.standard,
      appBarTheme: const AppBarTheme(centerTitle: false),
      cardTheme: CardThemeData(
        elevation: 0,
        margin: EdgeInsets.zero,
        color: scheme.surface,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(16),
          side: BorderSide(color: scheme.outlineVariant),
        ),
      ),
      navigationBarTheme: NavigationBarThemeData(
        backgroundColor: scheme.surface,
        indicatorColor: scheme.primaryContainer,
        indicatorShape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(9),
        ),
      ),
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          minimumSize: const Size(48, 48),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(9)),
        ),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(
          minimumSize: const Size(48, 48),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(9)),
        ),
      ),
      inputDecorationTheme: InputDecorationTheme(
        border: OutlineInputBorder(borderRadius: BorderRadius.circular(14)),
        filled: true,
      ),
      textTheme: const TextTheme(
        headlineLarge: TextStyle(
          fontWeight: FontWeight.w800,
          letterSpacing: -1,
        ),
        headlineSmall: TextStyle(
          fontWeight: FontWeight.w700,
          letterSpacing: -.5,
        ),
        titleLarge: TextStyle(fontWeight: FontWeight.w700),
      ),
    );
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: _signals,
    builder: (context, _) {
      final settings = widget.controller.settings;
      return MaterialApp(
        key: ValueKey(widget.controller.requiresLogin),
        title: 'Rastreador Gg',
        debugShowCheckedModeBanner: false,
        locale: const Locale('es', 'MX'),
        supportedLocales: const [Locale('es', 'MX')],
        localizationsDelegates: GlobalMaterialLocalizations.delegates,
        theme: _theme(Brightness.light, settings.highContrast),
        darkTheme: _theme(Brightness.dark, settings.highContrast),
        themeMode: switch (settings.theme) {
          'light' => ThemeMode.light,
          'dark' => ThemeMode.dark,
          _ => ThemeMode.system,
        },
        builder: (context, child) {
          final media = MediaQuery.of(context);
          return MediaQuery(
            data: media.copyWith(
              textScaler: settings.largeText
                  ? media.textScaler.clamp(minScaleFactor: 1.25)
                  : media.textScaler,
              disableAnimations:
                  media.disableAnimations || settings.reduceMotion,
            ),
            child: child!,
          );
        },
        home: widget.controller.initialized
            ? (widget.controller.requiresLogin
                  ? LoginPage(controller: widget.controller)
                  : TrackerShell(
                      controller: widget.controller,
                      journey: _journey,
                    ))
            : const Scaffold(body: Center(child: CircularProgressIndicator())),
      );
    },
  );
}
