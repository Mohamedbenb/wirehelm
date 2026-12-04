import 'dart:convert';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';

import '../ssh/ssh_session.dart';
import 'linux_desktop.dart';

class ModelJobs {
  ModelJobs(this.session, this.deviceId);
  final SshSession session;
  final String deviceId;
  Object? _client;
  Future<String>? _installed;

  static String newId() {
    final random = Random.secure();
    return List.generate(
      16,
      (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0'),
    ).join();
  }

  Future<String> _install(Object client) async {
    final script = utf8.encode(
      await rootBundle.loadString('assets/desktop/model_jobs.py'),
    );
    final digest = sha256.convert(script).toString();
    final path = '"\$HOME/.local/share/wirehelm/model-jobs/$digest.py"';
    final command =
        'set -eu; umask 077; mkdir -p "\$HOME/.local/share/wirehelm/model-jobs"; '
        'dest=$path; if [ ! -f "\$dest" ]; then tmp=\$(mktemp "\$dest.XXXXXX"); '
        'trap \'rm -f "\$tmp"\' EXIT; cat > "\$tmp"; '
        'echo "$digest  \$tmp" | sha256sum -c - >/dev/null; mv "\$tmp" "\$dest"; fi; echo READY';
    if (!identical(client, session.client) || session.deviceId != deviceId) {
      throw StateError('PC connection changed.');
    }
    final result = await session.run(
      'sh -c ${desktopShellQuote(command)}',
      input: script,
      timeout: const Duration(seconds: 20),
    );
    if (utf8.decode(result, allowMalformed: true).trim() != 'READY') {
      throw StateError('Could not install the PC job worker.');
    }
    return 'python3 $path';
  }

  Future<Map<String, dynamic>> call(Map<String, Object?> request) async {
    final client = session.client;
    if (client == null ||
        !session.isConnected ||
        session.deviceId != deviceId) {
      throw StateError('Reconnect to this PC.');
    }
    if (!identical(_client, client)) {
      _client = client;
      _installed = null;
    }
    final installing = _installed ??= _install(client);
    late String command;
    try {
      command = await installing;
    } catch (_) {
      if (identical(installing, _installed)) _installed = null;
      rethrow;
    }
    if (!identical(client, session.client) || session.deviceId != deviceId) {
      throw StateError('PC connection changed.');
    }
    final bytes = await session.run(
      command,
      input: utf8.encode(jsonEncode(request)),
      timeout: Duration(
        seconds: ['load', 'unload'].contains(request['op']) ? 190 : 20,
      ),
    );
    final value = jsonDecode(utf8.decode(bytes)) as Map<String, dynamic>;
    if (value['error'] case final String error) throw StateError(error);
    return value;
  }
}
