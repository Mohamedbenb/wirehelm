import 'dart:convert';
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../models/device.dart';
import '../services/linux_desktop.dart';
import '../services/ssh_biometric_secret.dart';
import '../ssh/ssh_session.dart';

typedef _Window = ({int id, int count, bool regular, String? title});
typedef _Backup = ({String id, String name, DateTime savedAt, bool regular});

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
  List<_Window>? _windows;
  List<_Window>? _regularWindows;
  bool _regularBackups = false;
  bool _checking = false;
  String? _windowError;
  late final AppLifecycleListener _listener;

  @override
  void initState() {
    super.initState();
    _listener = AppLifecycleListener(
      onResume: () {
        if (ModalRoute.of(context)?.isCurrent == true) _refreshWindows();
      },
    );
    _refreshWindows();
  }

  @override
  void dispose() {
    _listener.dispose();
    super.dispose();
  }

  Future<void> _refreshWindows() async {
    if (_checking || _busy) return;
    final session = widget.session;
    final client = session.client;
    bool valid() =>
        client != null &&
        identical(client, session.client) &&
        session.isConnected &&
        session.deviceId == widget.device.id &&
        session.hostKeyIdentity != null;
    setState(() {
      _checking = true;
      _windowError = null;
    });
    List<_Window>? windows;
    List<_Window>? regularWindows;
    var regularBackups = false;
    String? error;
    try {
      if (!valid()) throw StateError('offline');
      final raw = await session.run(
        'sh -c ${desktopShellQuote(_helperCommand)}',
        input: utf8.encode('{"operation":"windows"}'),
        timeout: const Duration(seconds: 10),
      );
      if (!valid()) throw StateError('offline');
      final body = utf8.decode(raw).trim();
      final reply = body.startsWith('{') ? jsonDecode(body) : {'status': body};
      if (reply['status'] == 'windows' && reply['windows'] is List) {
        windows = _parseWindows(reply['windows']);
        if (windows == null) throw const FormatException();
        if (reply['regularWindows'] case final List entries) {
          regularWindows = _parseWindows(entries, regular: true);
        }
        if (reply['protocol'] case {'backupScopes': final List scopes}) {
          regularBackups = scopes.contains('regular');
        }
      } else {
        error = switch (reply['status']) {
          'failed' || 'reload_addon' => 'Update Wirehelm Private Tabs to 0.2.1 and reload it to see tab counts.',
          final String status =>
            _results[status] ?? 'Window counts unavailable.',
          _ => 'Window counts unavailable.',
        };
      }
    } catch (_) {
      error = 'Could not check Firefox. Reconnect or refresh.';
    }
    if (mounted) {
      setState(() {
        _windows = windows;
        _regularWindows = regularWindows;
        _regularBackups = regularBackups;
        _windowError = error;
        _checking = false;
      });
    }
  }

  static List<_Window>? _parseWindows(List entries, {bool regular = false}) {
    final windows = [
      for (final entry in entries)
        if (entry case {'id': final int id, 'tabCount': final int count}
            when id >= 0 && count > 0)
          (
            id: id,
            count: count,
            regular: regular,
            title: regular && entry['title'] is String
                ? entry['title'] as String
                : null,
          ),
    ];
    if (windows.length != entries.length ||
        windows.map((w) => w.id).toSet().length != windows.length) {
      return null;
    }
    return windows;
  }

  static const _helperCommand = r'''
helper="$HOME/.local/lib/wirehelm/firefox-private-session/bridge.py"
if [ ! -r "$helper" ]; then printf 'bridge_missing\n'; exit 0; fi
exec /usr/bin/python3 "$helper" sessions''';

  // Keep in sync with MAX_LINK_BYTES in the PC helper.
  static const _maxLinkBytes = 32768;
  static final _linkPrefix = RegExp(
    r'^https?://([^/?#]+)',
    caseSensitive: false,
  );
  static final _linkControlCharacters = RegExp(r'[\x00-\x1f\x7f\\]');
  static final _linkWhitespace = RegExp(r'[\s\u0085]');

  static String _encodeLinkSpaces(String link) =>
      link.replaceAllMapped(_linkWhitespace, (match) {
        return Uri.encodeComponent(match.group(0)!);
      });

  bool _busy = false;
  String? _status;
  bool _failed = false;
  List<_Backup>? _backups;

  static const _results = <String, String>{
    'saved': 'Firefox tabs saved on the PC.',
    'already_saved': 'These tabs already have a saved backup.',
    'restored': 'Firefox tabs reopened on the PC.',
    'deleted': 'Backup deleted.',
    'renamed': 'Backup renamed.',
    'select_private_window':
        'Focus the private Firefox window you want to save.',
    'no_private_window': 'Open a private Firefox window on the PC first.',
    'private_window_changed':
        'That window or its tab count changed. Choose again.',
    'window_changed': 'That window or its tab count changed. Choose again.',
    'addon_update': 'Update the Firefox add-on to use this backup action.',
    'unsupported_tabs': 'The window contains pages the add-on cannot reopen.',
    'snapshot_too_large': 'This Firefox window is too large to save.',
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

  Future<void> _run(
    String operation, {
    String? name,
    String? id,
    _Window? target,
    bool closeAfterSave = false,
  }) async {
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
      result = await _authorizeAndSend(
        operation,
        name,
        id,
        connected,
        target: target,
        closeAfterSave: closeAfterSave,
      );
    } on PlatformException {
      result = {'status': 'biometrics_failed'};
    } catch (_) {
      // Only display known status messages from the PC.
    }
    if (!mounted) return;
    final status = result['status'];
    final saved = status == 'saved' || status == 'already_saved';
    final message =
        _results[status] ?? 'The PC could not complete the request.';
    final closeMessage = switch (result['closeStatus']) {
      'closed' => ' The private window was closed.',
      'window_changed' =>
        ' The tabs changed during saving, so the window stayed open.',
      'addon_update' =>
        ' Update the Firefox add-on to close the window from Wirehelm.',
      'close_unconfirmed' => ' Firefox did not confirm that the window closed.',
      _ =>
        closeAfterSave
            ? ' Update the PC helper to close the window from Wirehelm.'
            : '',
    };
    setState(() {
      _busy = false;
      _failed = !{
        'saved',
        'already_saved',
        'canceled',
        'restored',
        'deleted',
        'renamed',
        'listed',
      }.contains(status);
      _status = status == 'listed' || status == 'canceled'
          ? null
          : saved
          ? '$message$closeMessage'
          : message;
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
                regular: entry['scope'] == 'regular',
              ),
        ];
      }
    });
    if (operation == 'save' || operation.startsWith('restore')) {
      await _refreshWindows();
    }
  }

  Future<Map<String, dynamic>> _authorizeAndSend(
    String operation,
    String? name,
    String? id,
    bool Function() connected, {
    _Window? target,
    required bool closeAfterSave,
  }) async {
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
        'restore_regular' => 'Opening Firefox on the PC…',
        'delete' => 'Deleting backup…',
        'rename' => 'Renaming backup…',
        _ => 'Loading saved sessions…',
      },
    );
    final needsDesktop = operation == 'save' || operation.startsWith('restore');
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
    Future<Map<String, dynamic>> send({int? windowId}) async {
      final input = Uint8List.fromList(
        utf8.encode(
          jsonEncode({
            'operation': operation == 'save' && target?.regular == true
                ? 'save_regular'
                : operation,
            'password': key,
            'name': ?name,
            'id': ?id,
            if (operation == 'save' && target?.regular != true)
              'chooseWindow': true,
            'windowId': ?windowId,
            'expectedCount': ?target?.count,
            if (closeAfterSave) 'closeAfterSave': true,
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

    final reply = await send(windowId: target?.id);
    if (reply['status'] != 'choose_private_window') return reply;
    if (!mounted || !connected()) return status('connection_changed');
    final entries = reply['windows'];
    if (entries is! List) return status('failed');
    final windows = _parseWindows(entries);
    if (windows == null || windows.length < 2) {
      return status('failed');
    }
    final windowId = await showDialog<int>(
      context: context,
      builder: (context) => SimpleDialog(
        title: const Text('Choose a private window'),
        children: [
          for (final (index, window) in windows.indexed)
            SimpleDialogOption(
              onPressed: () => Navigator.pop(context, window.id),
              child: Text(
                'Window ${index + 1} · ${window.count} ${window.count == 1 ? 'tab' : 'tabs'}',
              ),
            ),
          SimpleDialogOption(
            onPressed: () => Navigator.pop(context),
            child: const Text('Cancel'),
          ),
        ],
      ),
    );
    if (windowId == null) return status('canceled');
    if (!mounted ||
        !connected() ||
        !secret.matches(widget.device, widget.session)) {
      return status('connection_changed');
    }
    return send(windowId: windowId);
  }

  Future<void> _sendLink(List<_Window> windows) async {
    final session = widget.session;
    final client = session.client;
    final identity = session.hostKeyIdentity;
    bool connected() =>
        client != null &&
        identical(client, session.client) &&
        identity != null &&
        identity == session.hostKeyIdentity &&
        session.isConnected &&
        session.deviceId == widget.device.id;
    if (_busy || !connected()) return;
    setState(() {
      _failed = false;
      _status = null;
    });
    final form = GlobalKey<FormState>();
    var link = '';
    _Window? target = windows.length == 1 ? windows.single : null;
    final approved = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Send link to private Firefox'),
        content: Form(
          key: form,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextFormField(
                autofocus: true,
                keyboardType: TextInputType.url,
                autocorrect: false,
                enableSuggestions: false,
                decoration: const InputDecoration(
                  labelText: 'HTTP or HTTPS link',
                ),
                validator: (input) {
                  final value = input?.trim() ?? '';
                  final authority = _linkPrefix.firstMatch(value)?.group(1);
                  final uri = Uri.tryParse(value);
                  if (uri == null ||
                      authority == null ||
                      authority.contains('@') ||
                      _linkWhitespace.hasMatch(authority) ||
                      _linkControlCharacters.hasMatch(value) ||
                      uri.host.isEmpty ||
                      uri.port > 65535) {
                    return 'Enter a valid HTTP or HTTPS link.';
                  }
                  if (utf8.encode(_encodeLinkSpaces(value)).length >
                      _maxLinkBytes) {
                    return 'This link is too long (32 KiB maximum).';
                  }
                  return null;
                },
                onSaved: (value) => link = _encodeLinkSpaces(value!.trim()),
              ),
              const SizedBox(height: 12),
              if (windows.isEmpty)
                const Text('Firefox will open a new private window.')
              else if (windows.length > 1)
                DropdownButtonFormField<_Window>(
                  decoration: const InputDecoration(
                    labelText: 'Private window',
                  ),
                  items: [
                    for (final (index, window) in windows.indexed)
                      DropdownMenuItem(
                        value: window,
                        child: Text(
                          'Window ${index + 1} · ${window.count} tabs',
                        ),
                      ),
                  ],
                  onChanged: (value) => target = value,
                  validator: (value) =>
                      value == null ? 'Choose a private window.' : null,
                ),
            ],
          ),
        ),
        scrollable: true,
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () {
              if (form.currentState?.validate() != true) return;
              form.currentState!.save();
              Navigator.pop(dialogContext, true);
            },
            child: const Text('Send'),
          ),
        ],
      ),
    );
    if (!mounted || approved != true || _busy) return;
    if (!connected()) {
      setState(() {
        _failed = true;
        _status = _results['connection_changed'];
      });
      return;
    }
    setState(() {
      _busy = true;
      _failed = false;
      _status = 'Opening private tab on the PC…';
    });
    final input = Uint8List.fromList(
      utf8.encode(
        jsonEncode({
          'operation': 'open_tab',
          'url': link,
          'windowId': ?target?.id,
          'expectedCount': ?target?.count,
        }),
      ),
    );
    String status = 'failed';
    try {
      final raw = await session.run(
        'sh -c ${desktopShellQuote(_helperCommand)}',
        input: input,
        timeout: const Duration(seconds: 15),
      );
      final body = utf8.decode(raw).trim();
      status = body.startsWith('{')
          ? jsonDecode(body)['status'] as String
          : body;
    } catch (_) {
      // A URL must never be included in a status or error.
    } finally {
      input.fillRange(0, input.length, 0);
    }
    if (!mounted) return;
    setState(() {
      _busy = false;
      _failed = status != 'tab_opened';
      _status = switch (status) {
        'tab_opened' => 'Link opened in private Firefox on the PC.',
        'invalid_link' => 'Enter a valid HTTP or HTTPS link.',
        'addon_update' => 'Update Wirehelm Private Tabs to 0.2.2.',
        'reload_addon' => 'Update the PC helper and reload the Firefox add-on.',
        _ => _results[status] ?? 'Firefox could not open the private tab.',
      };
    });
    await _refreshWindows();
  }

  Future<void> _nameBackup([_Backup? backup, _Window? target]) async {
    var name = backup?.name ?? '';
    var closeAfterSave = false;
    final title = backup != null
        ? 'Rename backup'
        : target?.regular == true
        ? 'Save regular window'
        : 'Save private window';
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(title),
        scrollable: true,
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (target != null)
              Text(
                target.title ??
                    '${target.count} ${target.count == 1 ? "tab" : "tabs"}',
                maxLines: 3,
                overflow: TextOverflow.ellipsis,
              ),
            TextFormField(
              initialValue: name,
              autofocus: true,
              maxLength: 80,
              decoration: const InputDecoration(
                labelText: 'Backup name (optional)',
              ),
              onChanged: (value) => name = value,
              onFieldSubmitted: (_) => Navigator.pop(context, true),
            ),
            if (backup == null && target?.regular != true)
              StatefulBuilder(
                builder: (_, setDialogState) => CheckboxListTile(
                  contentPadding: EdgeInsets.zero,
                  controlAffinity: ListTileControlAffinity.leading,
                  title: const Text('Close private window after saving'),
                  value: closeAfterSave,
                  onChanged: (value) =>
                      setDialogState(() => closeAfterSave = value == true),
                ),
              ),
          ],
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
        target: target,
        closeAfterSave: closeAfterSave,
      );
    }
  }

  String _backupName(_Backup backup) => backup.name.isEmpty
      ? (backup.regular ? 'Regular window' : 'Private window')
      : backup.name;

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
        subtitle: Text(
          '${backup.regular ? "Regular" : "Private"} · $date · $time',
        ),
        trailing: PopupMenuButton<String>(
          tooltip: 'Backup actions',
          enabled: !_busy,
          onSelected: (action) {
            switch (action) {
              case 'restore':
                _run(
                  backup.regular ? 'restore_regular' : 'restore',
                  id: backup.id,
                );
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
    appBar: AppBar(title: const Text('Firefox tabs')),
    body: SafeArea(
      child: ListView(
        padding: const EdgeInsets.all(20),
        children: [
          Text(
            widget.device.name,
            style: Theme.of(context).textTheme.titleMedium,
          ),
          const SizedBox(height: 12),
          const Text('Firefox window backups are encrypted on this PC.'),
          const SizedBox(height: 20),
          Text(
            'Regular windows',
            style: Theme.of(context).textTheme.titleMedium,
          ),
          if (!_checking)
            if (_regularWindows case final windows?) ...[
              if (windows.isEmpty) const Text('No regular windows open'),
              for (final (index, window) in windows.indexed)
                Card.filled(
                  child: ListTile(
                    title: Text(
                      window.title ?? 'Regular window ${index + 1}',
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                    subtitle: Text(
                      '${window.count} ${window.count == 1 ? "tab" : "tabs"}',
                    ),
                    trailing: _regularBackups
                        ? IconButton(
                            tooltip: 'Save regular window',
                            onPressed: _busy
                                ? null
                                : () => _nameBackup(null, window),
                            icon: const Icon(Icons.save_outlined),
                          )
                        : null,
                    onTap: _busy || !_regularBackups
                        ? null
                        : () => _nameBackup(null, window),
                  ),
                ),
              if (windows.isNotEmpty && !_regularBackups)
                const Text(
                  'Update the Firefox add-on to 0.2.4 and the PC helper to show titles and save regular windows.',
                ),
            ] else if (_windows != null)
              const Text(
                'Update the Firefox add-on to 0.2.3 and the PC helper to see regular windows.',
              ),
          const SizedBox(height: 12),
          Row(
            children: [
              Expanded(
                child: Text(switch (_windows?.length) {
                  0 => 'No private windows open',
                  1 => '1 private window open',
                  final int n => '$n private windows open',
                  _ => 'Open private windows',
                }, style: Theme.of(context).textTheme.titleMedium),
              ),
              IconButton(
                tooltip: 'Refresh windows',
                onPressed: _checking || _busy ? null : _refreshWindows,
                icon: const Icon(Icons.refresh),
              ),
            ],
          ),
          if (_checking)
            const LinearProgressIndicator()
          else if (_windows case final windows?) ...[
            for (final (index, window) in windows.indexed)
              Card.filled(
                child: ListTile(
                  title: Text(
                    'Window ${index + 1} · ${window.count} ${window.count == 1 ? "tab" : "tabs"}',
                  ),
                  enabled: !_busy,
                  trailing: const Icon(Icons.save_outlined),
                  onTap: _busy ? null : () => _nameBackup(null, window),
                ),
              ),
            if (windows.isNotEmpty) const Text('Tap a window to save it.'),
          ] else ...[
            if (_windowError != null) Text(_windowError!),
            FilledButton.icon(
              onPressed: _busy ? null : () => _nameBackup(),
              icon: const Icon(Icons.save_outlined),
              label: const Text('Save private window'),
            ),
          ],
          const SizedBox(height: 8),
          FilledButton.tonalIcon(
            onPressed: _busy || _checking || _windows == null
                ? null
                : () => _sendLink(_windows!),
            icon: const Icon(Icons.send_outlined),
            label: const Text('Send link'),
          ),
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
