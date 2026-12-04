import 'dart:convert';

import 'package:flutter/services.dart';

import '../models/device.dart';
import '../ssh/ssh_session.dart';
import 'linux_desktop.dart';
import 'ssh_biometric_secret.dart';

const _helper = '/usr/local/libexec/wirehelm-plasma-sign-in';
const _command =
    'if [ -x $_helper ]; then exec /usr/bin/sudo -n $_helper 2>/dev/null; '
    'else printf "helper-missing\\n"; fi';

enum PlasmaFirstSignIn { signedIn, alreadySignedIn, cancelled }

enum PlasmaGreeterSetup { available, missing, permissionUnconfirmed }

/// Checks installation and sudo policy without running the greeter helper.
Future<PlasmaGreeterSetup> checkPlasmaGreeterSetup(SshSession session) async {
  const command =
      'if [ ! -x $_helper ]; then printf missing; '
      'elif /usr/bin/sudo -n -l -- $_helper >/dev/null 2>&1; then printf available; '
      'else printf permission; fi';
  final output = await session.run(
    'sh -c ${desktopShellQuote(command)}',
    timeout: const Duration(seconds: 8),
  );
  return switch (utf8.decode(output, allowMalformed: true).trim()) {
    'available' => PlasmaGreeterSetup.available,
    'missing' => PlasmaGreeterSetup.missing,
    _ => PlasmaGreeterSetup.permissionUnconfirmed,
  };
}

const _errors = <String, String>{
  'helper-missing': 'Install the Wirehelm sign-in helper on the PC first.',
  'no-greeter': 'The physical Plasma sign-in screen is unavailable.',
  'password-field-unavailable':
      'The Plasma password field could not be verified.',
  'account-unconfirmed':
      'Wirehelm could not confirm your account is the only sign-in account.',
  'screen-changed': 'The PC sign-in screen changed. Try again.',
  'invalid-password': 'The saved password could not be entered.',
  'busy': 'Another sign-in request is active.',
  'sign-in-unconfirmed':
      'Plasma did not confirm sign-in. Check the PC before retrying.',
};

Future<PlasmaFirstSignIn> signInToPlasma(
  Device device,
  SshSession session, {
  required bool Function() cancelled,
  Future<bool?> Function()? biometricsAvailable,
  Future<bool> Function()? canSubmit,
}) async {
  final client = session.client;
  bool eligible() =>
      client != null &&
      identical(client, session.client) &&
      session.isConnected &&
      session.deviceId == device.id &&
      session.authenticatedUsername == device.username &&
      session.hostKeyIdentity != null;

  Future<bool> canContinue() async =>
      !cancelled() && (canSubmit == null || await canSubmit()) && !cancelled();

  Future<String> request(Map<String, String> payload) async {
    if (!eligible()) {
      throw StateError('Connect to the verified PC through SSH first.');
    }
    final input = Uint8List.fromList(utf8.encode(jsonEncode(payload)));
    try {
      final response = await session.run(
        'sh -c ${desktopShellQuote(_command)}',
        input: input,
        timeout: const Duration(seconds: 36),
      );
      return utf8.decode(response, allowMalformed: true).trim();
    } finally {
      input.fillRange(0, input.length, 0);
    }
  }

  if (cancelled()) return PlasmaFirstSignIn.cancelled;
  final probe = await request({'action': 'probe'});
  if (cancelled()) return PlasmaFirstSignIn.cancelled;
  if (probe == 'already-signed-in') return PlasmaFirstSignIn.alreadySignedIn;
  final target = RegExp(r'^ready ([A-Za-z0-9]+)$').firstMatch(probe)?.group(1);
  if (target == null) throw _failure(probe);
  final credential = await SshBiometricSecret.forSession(
    device,
    session,
    purpose: SshBiometricPurpose.administrator,
    biometricsAvailable: biometricsAvailable,
  );
  if (cancelled()) return PlasmaFirstSignIn.cancelled;
  if (credential == null || !eligible()) {
    throw StateError('Strong phone biometrics are unavailable for this PC.');
  }
  if (!await credential.exists()) {
    throw StateError(
      'Set up Administrator password in this PC’s Wirehelm tools first.',
    );
  }
  if (!await canContinue()) return PlasmaFirstSignIn.cancelled;
  if (!eligible() || !credential.matches(device, session)) {
    throw _failure('screen-changed');
  }
  final String? password;
  try {
    password = await credential.read();
  } on PlatformException {
    if (cancelled()) return PlasmaFirstSignIn.cancelled;
    throw StateError('Biometric password access did not complete.');
  }
  if (!await canContinue()) return PlasmaFirstSignIn.cancelled;
  if (password == null) {
    throw StateError('Set your biometric password again in Wirehelm.');
  }
  if (!eligible() || !credential.matches(device, session)) {
    throw _failure('screen-changed');
  }
  final status = await request({
    'action': 'sign-in',
    'session': target,
    'password': password,
  });
  if (cancelled()) return PlasmaFirstSignIn.cancelled;
  if (status == 'signed-in') return PlasmaFirstSignIn.signedIn;
  if (status == 'already-signed-in') return PlasmaFirstSignIn.alreadySignedIn;
  throw _failure(status);
}

StateError _failure(String status) => StateError(
  _errors[status] ?? 'The PC could not complete the sign-in request.',
);
