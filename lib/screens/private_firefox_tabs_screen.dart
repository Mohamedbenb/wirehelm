import 'dart:convert';
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../models/device.dart';
import '../services/linux_desktop.dart';
import '../services/ssh_biometric_secret.dart';
import '../ssh/ssh_session.dart';

typedef _Backup = ({String id, String name, DateTime savedAt});

class PrivateFirefoxTabsScreen extends StatefulWidget {
  const PrivateFirefoxTabsScreen({
    super.key,
    required this.device,
    required this.session,
  });

  final Device device;
  final SshSession session;

  @override
  State<PrivateFirefoxTabsScreen> createState() => _PrivateFirefoxTabsState();
}

class _PrivateFirefoxTabsState extends State<PrivateFirefoxTabsScreen> {
  bool _busy = false;
  String? _status;
  bool _failed = false;
  List<_Backup>? _backups;

  static const _results = <String, String>{
    'saved': 'Private tabs saved on the PC.',
    'restored': 'Private tabs reopened on the PC.',
    'deleted': 'Backup deleted.',
    'renamed': 'Backup renamed.',
    'select_private_window':
        'Focus the private Firefox window you want to save.',
    'unsupported_tabs': 'The window contains pages the add-on cannot reopen.',
    'snapshot_too_large': 'This private window is too large to save.',
    'backup_missing': 'This backup is no longer on the PC. Refresh the list.',
    'wrong_passphrase': 'This phone’s key could not open the saved backup.',
    'key_missing': 'This phone has no key for that backup.',
    'biometrics_unavailable': 'Set up strong biometrics on this phone first.',
    'biometrics_failed': 'Biometric approval did not complete.',
    'connection_changed': 'The PC connection changed. Connect and try again.',
    'firefox_unavailable': 'Open Firefox and check that Wirehelm Private Tabs can run in private windows.',
    'bridge_missing': 'Install the Wirehelm Firefox helper on this PC first.',
    'reload_addon': 'Disable and re-enable Wirehelm Private Tabs in Firefox, then try again.',
    'helper_update': 'Update the Wirehelm Firefox helper on the PC first.',
    'library_full':
        'The backup library is full. Delete an older backup to make space.',
    'invalid_name': 'Use a backup name with up to 80 printable characters.',
    'desktop_required': 'Sign in to the PC’s desktop first.',
  };

  Future<void> _run(String operation, {String? name, String? id}) async {
    if (_busy) return;
    final session = widget.session;
    final client = session.client;
    bool connected() =>
        client != null &&
        identical(client, session.client) &&
        session.isConnected &&
        session.deviceId == widget.device.id &&
        session.hostKeyIdentity != null;
    if (!connected()) {
      setState(() {
        _failed = true;
        _status = 'Connect to the verified PC through SSH first.';
      });
      return;
    }

    setState(() {
      _busy = true;
      _failed = false;
      _status = 'Confirm on your phone…';
    });
    var result = <String, dynamic>{};
    try {
      result = await _authorizeAndSend(operation, name, id, connected);
    } on PlatformException {
      result = {'status': 'biometrics_failed'};
    } catch (_) {
      // Only display known status messages from the PC.
    }
    if (!mounted) return;
    final status = result['status'];
    setState(() {
      _busy = false;
      _failed = !{
        'saved',
        'restored',
        'deleted',
        'renamed',
        'listed',
      }.contains(status);
      _status = status == 'listed'
          ? null
          : _results[status] ?? 'The PC could not complete the request.';
      if (result['sessions'] case final List<dynamic> entries) {
        _backups = [
          for (final entry in entries)
            if (entry
                case {
                  'id': final String entryId,
                  'name': final String entryName,
                  'savedAt': final int savedAt,
                }
                when savedAt >= 0 && savedAt < 8640000000000)
              (
                id: entryId,
                name: entryName,
                savedAt: DateTime.fromMillisecondsSinceEpoch(savedAt * 1000),
              ),
        ];
      }
    });
  }

  Future<Map<String, dynamic>> _authorizeAndSend(
    String operation,
    String? name,
    String? id,
    bool Function() connected,
  ) async {
    Map<String, dynamic> status(String value) => {'status': value};
    final secret = await SshBiometricSecret.forSession(
      widget.device,
      widget.session,
      purpose: SshBiometricPurpose.firefoxBackup,
    );
    if (!mounted || !connected()) return status('connection_changed');
    if (secret == null) return status('biometrics_unavailable');
    final String? key;
    if (await secret.exists()) {
      if (!mounted || !connected()) return status('connection_changed');
      key = await secret.read();
    } else {
      if (operation != 'save') return status('key_missing');
      if (!mounted || !connected()) return status('connection_changed');
      final random = Random.secure();
      final keyBytes = Uint8List.fromList(
        List.generate(32, (_) => random.nextInt(256)),
      );
      key = base64Encode(keyBytes);
      keyBytes.fillRange(0, keyBytes.length, 0);
      await secret.save(key);
    }
    if (!mounted ||
        !connected() ||
        !secret.matches(widget.device, widget.session)) {
      return status('connection_changed');
    }
    if (key == null) return status('key_missing');
    setState(
      () => _status = switch (operation) {
        'save' => 'Saving on the PC…',
        'restore' => 'Opening Firefox on the PC…',
        'delete' => 'Deleting backup…',
        'rename' => 'Renaming backup…',
        _ => 'Loading saved sessions…',
      },
    );
    final needsDesktop = operation == 'save' || operation == 'restore';
    final command =
        (needsDesktop ? '$linuxDesktopEnvironment\n' : '') +
        r'''
helper="$HOME/.local/lib/wirehelm/firefox-private-session/bridge.py"
if [ ! -r "$helper" ]; then printf 'bridge_missing\n'; exit 0; fi
''' +
        (needsDesktop
            ? r'''
if [ -z "$WAYLAND_DISPLAY" ] && [ -z "$DISPLAY" ]; then
  printf 'desktop_required\n'; exit 0
fi
'''
            : '') +
        r'exec /usr/bin/python3 "$helper" sessions';
    final input = Uint8List.fromList(
      utf8.encode(
        jsonEncode({
          'operation': operation,
          'password': key,
          'name': ?name,
          'id': ?id,
        }),
      ),
    );
    try {
      final reply = await widget.session.run(
        'sh -c ${desktopShellQuote(command)}',
        input: input,
        timeout: const Duration(seconds: 70),
      );
      final body = utf8.decode(reply, allowMalformed: true).trim();
      if (body.isEmpty) return status('helper_update');
      if (!body.startsWith('{')) return status(body);
      return jsonDecode(body) as Map<String, dynamic>;
    } finally {
      input.fillRange(0, input.length, 0);
    }
  }

  Future<void> _nameBackup([_Backup? backup]) async {
    var name = backup?.name ?? '';
    final title = backup == null ? 'Save private window' : 'Rename backup';
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(title),
        content: TextFormField(
          initialValue: name,
          autofocus: true,
          maxLength: 80,
          decoration: const InputDecoration(
            labelText: 'Backup name (optional)',
          ),
          onChanged: (value) => name = value,
          onFieldSubmitted: (_) => Navigator.pop(context, true),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text(backup == null ? 'Save' : 'Rename'),
          ),
        ],
      ),
    );
    if (mounted && confirmed == true) {
      await _run(
        backup == null ? 'save' : 'rename',
        name: name.trim(),
        id: backup?.id,
      );
    }
  }

  String _backupName(_Backup backup) =>
      backup.name.isEmpty ? 'Private window' : backup.name;

  Future<void> _delete(_Backup backup) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Delete backup?'),
        content: Text('Delete “${_backupName(backup)}” from the PC?'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (mounted && confirmed == true) {
      await _run('delete', id: backup.id);
    }
  }

  Widget _backupTile(_Backup backup) {
    final l10n = MaterialLocalizations.of(context);
    final date = l10n.formatShortDate(backup.savedAt);
    final time = l10n.formatTimeOfDay(TimeOfDay.fromDateTime(backup.savedAt));
    return Card(
      child: ListTile(
        title: Text(_backupName(backup)),
        subtitle: Text('$date · $time'),
        trailing: PopupMenuButton<String>(
          tooltip: 'Backup actions',
          enabled: !_busy,
          onSelected: (action) {
            switch (action) {
              case 'restore':
                _run('restore', id: backup.id);
              case 'rename':
                _nameBackup(backup);
              case 'delete':
                _delete(backup);
            }
          },
          itemBuilder: (_) => const [
            PopupMenuItem(value: 'restore', child: Text('Restore')),
            PopupMenuItem(value: 'rename', child: Text('Rename')),
            PopupMenuItem(value: 'delete', child: Text('Delete')),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Private Firefox tabs')),
    body: SafeArea(
      child: ListView(
        padding: const EdgeInsets.all(20),
        children: [
          Text(
            widget.device.name,
            style: Theme.of(context).textTheme.titleMedium,
          ),
          const SizedBox(height: 12),
          const Text(
            'Backups of private Firefox windows are encrypted on this PC.',
          ),
          const SizedBox(height: 20),
          FilledButton.icon(
            onPressed: _busy ? null : () => _nameBackup(),
            icon: const Icon(Icons.save_outlined),
            label: const Text('Save private window'),
          ),
          const SizedBox(height: 8),
          OutlinedButton.icon(
            onPressed: _busy ? null : () => _run('list'),
            icon: Icon(_backups == null ? Icons.lock_open : Icons.refresh),
            label: Text(
              _backups == null
                  ? 'View saved sessions'
                  : 'Refresh saved sessions',
            ),
          ),
          if (_busy) const LinearProgressIndicator(),
          if (_status case final status?)
            Padding(
              padding: const EdgeInsets.only(top: 12),
              child: Semantics(
                liveRegion: true,
                child: Text(
                  status,
                  style: TextStyle(
                    color: _failed ? Theme.of(context).colorScheme.error : null,
                  ),
                ),
              ),
            ),
          if (_backups case final backups?) ...[
            const SizedBox(height: 16),
            if (backups.isEmpty) const Text('No saved sessions yet.'),
            for (final backup in backups) _backupTile(backup),
          ],
        ],
      ),
    ),
  );
}
