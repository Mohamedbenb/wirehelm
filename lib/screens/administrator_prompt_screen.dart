import 'dart:async';

import 'package:flutter/material.dart';

import '../models/device.dart';
import '../services/ssh_biometric_secret.dart';
import '../services/linux_desktop.dart';
import '../services/wayland_access.dart';
import '../ssh/ssh_session.dart';
import '../widgets/edge_panel_control_toggle.dart';
import '../widgets/wayland_access_button.dart';

class AdministratorPromptScreen extends StatefulWidget {
  const AdministratorPromptScreen({
    super.key,
    required this.device,
    required this.session,
    this.managePasswordOnly = false,
  });

  final Device device;
  final SshSession session;
  final bool managePasswordOnly;

  @override
  State<AdministratorPromptScreen> createState() => _AdministratorPromptState();
}

class _AdministratorPromptState extends State<AdministratorPromptScreen> {
  final _keyboard = WaylandKeyboard();
  final _password = TextEditingController();
  final _passwordFocus = FocusNode();
  SshBiometricSecret? _credential;
  bool _saved = false;
  bool _usePassword = false;
  bool _busy = true;
  String? _status;
  bool _failed = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) unawaited(_loadCredential());
    });
  }

  Future<void> _loadCredential() async {
    try {
      final credential = await SshBiometricSecret.forSession(
        widget.device,
        widget.session,
        purpose: SshBiometricPurpose.administrator,
      );
      final saved = await credential?.exists() ?? false;
      if (!mounted) return;
      _credential = credential;
      _saved = saved;
    } catch (_) {
      // Manual password entry works when the Android vault is unavailable.
    }
    if (!mounted) return;
    setState(() => _busy = false);
    if (_saved && !widget.managePasswordOnly) {
      await _verify(withBiometrics: true);
    }
  }

  bool get _isVisible {
    if (!mounted || ModalRoute.of(context)?.isCurrent != true) return false;
    final lifecycle = WidgetsBinding.instance.lifecycleState;
    return lifecycle == AppLifecycleState.resumed ||
        lifecycle == AppLifecycleState.inactive ||
        lifecycle == null;
  }

  Future<void> _run(String status, Future<void> Function() action) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _failed = false;
      _status = status;
    });
    try {
      await action();
    } on StateError catch (error) {
      _setStatus(error.message, failed: true);
    } catch (_) {
      _setStatus('Could not complete the request.', failed: true);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _setStatus(String message, {bool failed = false}) {
    if (!mounted) return;
    setState(() {
      _status = message;
      _failed = failed;
    });
  }

  Future<void> _verify({required bool withBiometrics}) async {
    final password = withBiometrics ? null : _password.text;
    if (password?.isEmpty == true) return;
    final device = widget.device;
    final session = widget.session;
    final client = session.client;
    final hostKey = session.hostKeyIdentity;
    final username = session.authenticatedUsername;
    bool canSend() =>
        _isVisible &&
        client != null &&
        identical(client, session.client) &&
        session.isConnected &&
        session.deviceId == device.id &&
        hostKey != null &&
        hostKey.isNotEmpty &&
        username != null &&
        username.isNotEmpty &&
        session.hostKeyIdentity == hostKey &&
        session.authenticatedUsername == username;

    await _run('Checking for a focused KDE prompt…', () async {
      if (!canSend()) throw StateError('Connect to the PC through SSH first.');
      await _keyboard.send(
        device,
        session,
        {'verifyAdministratorPrompt': true},
        canSend: () async => canSend(),
        onPermission: (restoring) {
          if (!restoring) {
            _setStatus('Allow keyboard access on the PC if KDE asks.');
          }
        },
      );
      if (!canSend()) return;
      String? value = password;
      if (withBiometrics) {
        final credential = _credential;
        if (credential == null || !credential.matches(device, session)) return;
        try {
          _setStatus('Confirm on your phone…');
          value = await credential.read();
        } catch (_) {
          throw StateError(
            'Biometric access did not complete. You can use the PC password.',
          );
        }
        if (!canSend()) return;
        if (value == null) {
          setState(() => _saved = false);
          throw StateError(
            'Set your biometric password again or type it here.',
          );
        }
      }
      _password.clear();
      await _keyboard.send(device, session, {
        'administratorPassword': value!,
      }, canSend: () async => canSend());
      _setStatus('Password and Enter sent. KDE finishes the authentication.');
    });
  }

  Future<void> _save() async {
    final credential = _credential;
    final password = _password.text;
    if (credential == null ||
        password.isEmpty ||
        !credential.matches(widget.device, widget.session)) {
      return;
    }
    await _run('Confirm on your phone…', () async {
      try {
        await credential.save(password);
      } catch (_) {
        throw StateError(
          'Biometric setup did not complete. You can still type the password.',
        );
      }
      if (!mounted) return;
      _password.clear();
      setState(() {
        _saved = true;
        _usePassword = false;
      });
      _setStatus('Biometric password set.');
    });
  }

  Future<void> _forget() async {
    final credential = _credential;
    if (credential == null ||
        !credential.matches(widget.device, widget.session)) {
      return;
    }
    await _run('Removing saved password…', () async {
      await credential.forget();
      if (!mounted) return;
      _password.clear();
      setState(() => _saved = false);
      _setStatus('Biometric password removed.');
    });
  }

  @override
  void dispose() {
    _keyboard.dispose();
    _password.dispose();
    _passwordFocus.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final showPassword = !_saved || _usePassword;
    return Scaffold(
      appBar: AppBar(
        title: Text(
          widget.managePasswordOnly
              ? 'Administrator password'
              : 'Verify administrator prompt',
        ),
        actions: [
          if (!widget.managePasswordOnly)
            WaylandAccessButton(
              device: widget.device,
              session: widget.session,
              mode: WaylandAccessMode.keyboard,
              enabled: !_busy,
            ),
        ],
      ),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.all(20),
          children: [
            Text(
              widget.device.name,
              style: Theme.of(context).textTheme.titleMedium,
            ),
            const SizedBox(height: 8),
            Text(
              widget.managePasswordOnly
                  ? 'Save the PC password once. Approve with biometrics whenever Wirehelm needs it for an administrator action.'
                  : 'Confirm the KDE request you expect on this PC. Wirehelm sends the password and presses Enter.',
            ),
            if (widget.managePasswordOnly && !_busy && _credential == null)
              const Text(
                'Connect over verified SSH and set up strong biometrics on this phone.',
              ),
            const SizedBox(height: 20),
            if (_saved && !widget.managePasswordOnly)
              FilledButton.icon(
                icon: const Icon(Icons.fingerprint),
                onPressed: _busy ? null : () => _verify(withBiometrics: true),
                label: const Text('Verify with biometrics'),
              ),
            if (_saved && !showPassword)
              TextButton(
                onPressed: _busy
                    ? null
                    : () {
                        setState(() => _usePassword = true);
                        _passwordFocus.requestFocus();
                      },
                child: Text(
                  widget.managePasswordOnly
                      ? 'Change PC password'
                      : 'Use or change PC password',
                ),
              ),
            if (showPassword) ...[
              TextField(
                controller: _password,
                focusNode: _passwordFocus,
                enabled: !_busy,
                obscureText: true,
                autocorrect: false,
                enableSuggestions: false,
                enableIMEPersonalizedLearning: false,
                enableInteractiveSelection: false,
                keyboardType: TextInputType.visiblePassword,
                textInputAction: TextInputAction.done,
                maxLength: 256,
                decoration: const InputDecoration(
                  labelText: 'PC administrator password',
                  border: OutlineInputBorder(),
                ),
                onSubmitted: (_) => widget.managePasswordOnly
                    ? _save()
                    : _verify(withBiometrics: false),
              ),
              ValueListenableBuilder(
                valueListenable: _password,
                builder: (context, entry, _) {
                  final canSubmit = !_busy && entry.text.isNotEmpty;
                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      if (!widget.managePasswordOnly)
                        FilledButton(
                          onPressed: canSubmit
                              ? () => _verify(withBiometrics: false)
                              : null,
                          child: const Text('Verify prompt'),
                        ),
                      if (_credential != null)
                        TextButton(
                          onPressed: canSubmit ? _save : null,
                          child: Text(
                            _saved
                                ? 'Update biometric password'
                                : 'Set biometric password',
                          ),
                        ),
                    ],
                  );
                },
              ),
            ],
            if (_saved)
              TextButton(
                onPressed: _busy ? null : _forget,
                child: const Text('Forget biometric password'),
              ),
            if (_busy) const LinearProgressIndicator(),
            if (_status case final status?)
              Padding(
                padding: const EdgeInsets.only(top: 12),
                child: Semantics(
                  liveRegion: true,
                  child: Text(
                    status,
                    style: TextStyle(color: _failed ? colorScheme.error : null),
                  ),
                ),
              ),
            if (!widget.managePasswordOnly)
              EdgePanelControlToggle(
                control: EdgePanelControl.administrator,
                deviceId: widget.device.id,
              ),
          ],
        ),
      ),
    );
  }
}
