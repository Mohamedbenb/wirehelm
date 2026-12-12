import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../models/device.dart';
import '../models/remote_command.dart';
import '../ssh/ssh_session.dart';
import '../utils/sudo_command.dart';
import 'linux_desktop.dart';

typedef Report = Map<String, dynamic>;

String serviceCommand(String unit, String action) {
  if (!RegExp(r'^[A-Za-z0-9_][A-Za-z0-9_@.:-]*\.service$').hasMatch(unit) ||
      !{'start', 'stop', 'restart'}.contains(action)) {
    throw ArgumentError('Invalid service action');
  }
  return '/usr/bin/systemctl --no-ask-password $action -- ${desktopShellQuote(unit)} && echo WH_OK';
}

class Infrastructure {
  Infrastructure(this.device, this.session) : _client = session.client;
  final Device device;
  final SshSession session;
  final Object? _client;
  static const _worker = 'assets/desktop/recorder.py';
  static const _path = r'"$HOME/.local/lib/wirehelm/recorder/recorder.py"';

  void check() {
    if (_client == null ||
        !session.isConnected ||
        session.deviceId != device.id ||
        !identical(_client, session.client)) {
      throw StateError('Connection changed. Reopen Infrastructure.');
    }
  }

  Future<int?> latency() async {
    check();
    final timer = Stopwatch()..start();
    try {
      await session.client!.ping().timeout(const Duration(seconds: 3));
      return timer.elapsedMilliseconds;
    } catch (_) {
      return null;
    }
  }

  Future<String> _run(String script, String input) async {
    check();
    final output = await session.run(
      'sh -c ${desktopShellQuote(script)}',
      input: utf8.encode(input),
      timeout: const Duration(seconds: 25),
    );
    check();
    return utf8.decode(output, allowMalformed: true).trim();
  }

  Future<Report> query(String action, [Report args = const {}]) async {
    final request = jsonEncode({'action': action, ...args});
    var output = await _run(
      'if test -f $_path; then exec python3 -I $_path; else echo WH_MISSING; fi',
      request,
    );
    final installed = !output.endsWith('WH_MISSING');
    if (!installed) {
      final source = await rootBundle.loadString(_worker);
      output = await _run(
        'exec python3 -I -c ${desktopShellQuote(source)}',
        request,
      );
    }
    final line = const LineSplitter()
        .convert(output)
        .where((s) => s.startsWith('WH1 '))
        .lastOrNull;
    if (line == null) {
      throw StateError(
        'No recorder response. Check Python 3.9+, SQLite and SSH.',
      );
    }
    final data = jsonDecode(line.substring(4)) as Report;
    if (data['error'] != null) throw StateError(data['error']);
    data['installed'] = installed;
    return data;
  }

  Future<void> install() async {
    final script = await rootBundle.loadString(
      'assets/desktop/install_recorder.sh',
    );
    if (!(await _run(
      script,
      await rootBundle.loadString(_worker),
    )).endsWith('WH_INSTALLED')) {
      throw StateError(
        'Could not start the recorder. Check user systemd and Python 3.9+.',
      );
    }
  }

  Future<void> stop() async {
    if (!(await _run(
      'systemctl --user --quiet disable --now wirehelm-recorder.service && echo WH_STOPPED',
      '',
    )).endsWith('WH_STOPPED')) {
      throw StateError('Could not stop recording.');
    }
  }

  Future<String?> _admin(
    BuildContext context,
    String name,
    String command,
  ) async {
    check();
    final out = await runCommandWithPrivileges(
      context: context,
      session: session,
      deviceName: device.name,
      command: RemoteCommand(
        id: 'infrastructure',
        name: name,
        category: 'System',
        requiresSudo: true,
      ),
      commandText: command,
      timeout: const Duration(seconds: 30),
    );
    check();
    return out == null ? null : utf8.decode(out, allowMalformed: true).trim();
  }

  Future<bool> service(BuildContext context, String unit, String action) async {
    final answer = await _admin(
      context,
      '$action $unit',
      serviceCommand(unit, action),
    );
    if (answer == null) return false;
    if (!answer.endsWith('WH_OK')) {
      throw StateError('Service change unconfirmed. Refresh before retrying.');
    }
    return true;
  }

  Future<String?> storage(BuildContext context, List disks) {
    final checks = disks
        .whereType<String>()
        .where((d) => RegExp(r'^(nvme\d+n\d+|sd[a-z]+)$').hasMatch(d))
        .map(
          (d) => 'echo /dev/$d; /usr/bin/smartctl -n standby -H /dev/$d 2>&1',
        );
    return _admin(
      context,
      'Read storage health',
      [...checks, '/usr/bin/btrfs scrub status / 2>&1', 'echo'].join('; '),
    );
  }

  Future<bool> authorize() async {
    check();
    final ok = await const MethodChannel('remote_control/desktop_unlock')
        .invokeMethod<bool>('authenticate', {'device': device.name});
    check();
    return ok == true;
  }
}
