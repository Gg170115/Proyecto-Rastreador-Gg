import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../data/tracker_controller.dart';
import 'pairing_scanner_page.dart';

class LoginPage extends StatefulWidget {
  const LoginPage({super.key, required this.controller});
  final TrackerController controller;
  @override
  State<LoginPage> createState() => _LoginPageState();
}

class _LoginPageState extends State<LoginPage> {
  final _form = GlobalKey<FormState>();
  final _username = TextEditingController();
  final _password = TextEditingController();
  final _confirmation = TextEditingController();
  final _pairingCode = TextEditingController();
  final _confirmationFocus = FocusNode();
  final _codeFocus = FocusNode();
  bool _busy = false, _visible = false, _register = false;
  String? _error;
  @override
  void initState() {
    super.initState();
    _username.text = widget.controller.settings.accountUsername;
  }

  @override
  void dispose() {
    _username.dispose();
    _password.dispose();
    _confirmation.dispose();
    _pairingCode.dispose();
    _confirmationFocus.dispose();
    _codeFocus.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (_busy || !_form.currentState!.validate()) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      if (_register) {
        await widget.controller.register(
          _username.text,
          _password.text,
          _pairingCode.text,
        );
      } else {
        await widget.controller.signIn(_username.text, _password.text);
      }
      if (mounted) {
        _password.clear();
        _confirmation.clear();
        _pairingCode.clear();
      }
    } catch (error) {
      if (mounted) {
        setState(
          () => _error = error is FormatException
              ? error.message
              : 'No se pudo conectar. Revisa tu internet e intenta otra vez.',
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  bool get _canScan =>
      !kIsWeb &&
      (defaultTargetPlatform == TargetPlatform.android ||
          defaultTargetPlatform == TargetPlatform.iOS);

  Future<void> _scanPairing() async {
    final code = await Navigator.of(context).push<String>(
      MaterialPageRoute(builder: (_) => const PairingScannerPage()),
    );
    if (!mounted || !_register || code == null) return;
    _pairingCode.text = code;
    setState(() => _error = null);
  }

  Future<void> _enterDemo() async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await widget.controller.enterDemo();
    } catch (_) {
      if (mounted) {
        setState(() => _error = 'No se pudo iniciar. Intenta otra vez.');
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    body: SafeArea(
      child: Center(
        child: SingleChildScrollView(
          keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
          padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 20),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 440),
            child: AutofillGroup(
              child: Form(
                key: _form,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Align(
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          color: Theme.of(context).colorScheme.primaryContainer,
                          borderRadius: BorderRadius.circular(18),
                        ),
                        child: Padding(
                          padding: const EdgeInsets.all(12),
                          child: Icon(
                            Icons.location_on_outlined,
                            size: 32,
                            color: Theme.of(context)
                                .colorScheme
                                .onPrimaryContainer,
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(height: 12),
                    Text(
                      'Rastreador Gg',
                      textAlign: TextAlign.center,
                      style: Theme.of(context).textTheme.headlineSmall,
                    ),
                    const SizedBox(height: 22),
                    TextFormField(
                      controller: _username,
                      enabled: !_busy,
                      autofillHints: const [AutofillHints.username],
                      autocorrect: false,
                      textInputAction: TextInputAction.next,
                      decoration: const InputDecoration(
                        labelText: 'Usuario',
                        prefixIcon: Icon(Icons.person_outline),
                      ),
                      validator: (v) {
                        if (v == null || v.trim().isEmpty) {
                          return 'Escribe tu usuario';
                        }
                        if (_register &&
                            !RegExp(r'^[a-z0-9][a-z0-9_-]{2,39}$')
                                .hasMatch(v.trim().toLowerCase())) {
                          return 'De 3 a 40 caracteres: letras, números, _ o -';
                        }
                        return null;
                      },
                    ),
                    const SizedBox(height: 16),
                    TextFormField(
                      controller: _password,
                      enabled: !_busy,
                      obscureText: !_visible,
                      autovalidateMode: _register
                          ? AutovalidateMode.onUserInteraction
                          : AutovalidateMode.disabled,
                      autofillHints: [
                        _register
                            ? AutofillHints.newPassword
                            : AutofillHints.password,
                      ],
                      autocorrect: false,
                      enableSuggestions: false,
                      textInputAction: _register
                          ? TextInputAction.next
                          : TextInputAction.done,
                      onEditingComplete: _register
                          ? _confirmationFocus.requestFocus
                          : null,
                      onFieldSubmitted: _register ? null : (_) => _submit(),
                      decoration: InputDecoration(
                        labelText: 'Contraseña',
                        helperText: _register ? 'De 12 a 128 caracteres' : null,
                        prefixIcon: const Icon(Icons.lock_outline),
                        suffixIcon: IconButton(
                          tooltip: _visible
                              ? 'Ocultar contraseña'
                              : 'Mostrar contraseña',
                          onPressed: _busy
                              ? null
                              : () => setState(() => _visible = !_visible),
                          icon: Icon(
                            _visible ? Icons.visibility_off : Icons.visibility,
                          ),
                        ),
                      ),
                      validator: (v) {
                        if (v == null || v.isEmpty) {
                          return 'Escribe tu contraseña';
                        }
                        if (_register && (v.length < 12 || v.length > 128)) {
                          return 'Tienes ${v.length}; usa de 12 a 128';
                        }
                        return null;
                      },
                    ),
                    if (_register) ...[
                      const SizedBox(height: 16),
                      TextFormField(
                        controller: _confirmation,
                        focusNode: _confirmationFocus,
                        onEditingComplete: _codeFocus.requestFocus,
                        enabled: !_busy,
                        obscureText: !_visible,
                        autocorrect: false,
                        enableSuggestions: false,
                        decoration: const InputDecoration(
                          labelText: 'Repite la contraseña',
                        ),
                        validator: (v) => v != _password.text
                            ? 'Las contraseñas no coinciden'
                            : null,
                        textInputAction: TextInputAction.next,
                      ),
                      const SizedBox(height: 16),
                      TextFormField(
                        controller: _pairingCode,
                        focusNode: _codeFocus,
                        textInputAction: TextInputAction.done,
                        enabled: !_busy,
                        obscureText: true,
                        autocorrect: false,
                        enableSuggestions: false,
                        decoration: const InputDecoration(
                          labelText: 'Código de vinculación',
                          prefixIcon: Icon(Icons.link),
                        ),
                        validator: (v) => v == null || v.trim().isEmpty
                            ? 'Escribe el código del rastreador'
                            : null,
                        onFieldSubmitted: (_) => _submit(),
                      ),
                      Wrap(
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          if (_canScan)
                            TextButton.icon(
                              onPressed: _busy ? null : _scanPairing,
                              icon: const Icon(Icons.qr_code_scanner),
                              label: const Text('Escanear QR'),
                            ),
                          IconButton(
                            tooltip: '¿Dónde está el código?',
                            icon: const Icon(Icons.help_outline),
                            onPressed: () => showDialog<void>(
                              context: context,
                              builder: (context) => AlertDialog(
                                title: const Text('QR y código'),
                                content: const Text(
                                  'En la PC que configuró el rastreador, abre '
                                  'Dispositivo → Vinculación → Mostrar QR y código.',
                                ),
                                actions: [
                                  TextButton(
                                    onPressed: () =>
                                        Navigator.of(context).pop(),
                                    child: const Text('Entendido'),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ],
                      ),
                    ],
                    if (_error != null)
                      Padding(
                        padding: const EdgeInsets.symmetric(vertical: 16),
                        child: Text(
                          _error!,
                          semanticsLabel: _error,
                          style: TextStyle(
                            color: Theme.of(context).colorScheme.error,
                          ),
                        ),
                      ),
                    const SizedBox(height: 24),
                    FilledButton(
                      onPressed: _busy ? null : _submit,
                      child: _busy
                          ? const SizedBox(
                              width: 22,
                              height: 22,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : Text(
                              _register ? 'Crear cuenta y conectar' : 'Entrar',
                            ),
                    ),
                    TextButton(
                      onPressed: _busy
                          ? null
                          : () => setState(() {
                              _register = !_register;
                              _visible = false;
                              _error = null;
                              _form.currentState?.reset();
                              _password.clear();
                              _confirmation.clear();
                              _pairingCode.clear();
                            }),
                      child: Text(
                        _register ? 'Ya tengo cuenta · Entrar' : 'Crear cuenta',
                      ),
                    ),
                    if (!_register)
                      Align(
                        alignment: Alignment.centerRight,
                        child: IconButton(
                          tooltip: 'Ver demostración',
                          onPressed: _busy ? null : _enterDemo,
                          icon: const Icon(Icons.science_outlined),
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    ),
  );
}
