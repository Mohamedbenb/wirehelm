import 'dart:async';

import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/device.dart';
import '../services/linux_health.dart';
import '../services/pi_wake.dart';
import '../services/plasma_desktop_resume.dart';
import '../services/plasma_first_sign_in.dart';
import '../services/wayland_access.dart';
import '../services/workflow.dart';
import '../ssh/ssh_session.dart';
import '../widgets/desktop_recovery.dart';
import 'remote_desktop_screen.dart';

class LinuxHealthScreen extends StatefulWidget {
  final Device device;
  final SshSession session;
  final List<Device> peerDevices;
  final Future<void> Function(Device)? onOpenPeer;
  final Future<SshSession> Function(Device)? onConnectPeer;

  const LinuxHealthScreen({
    super.key,
    required this.device,
    required this.session,
    this.peerDevices = const [],
    this.onOpenPeer,
    this.onConnectPeer,
  });

  @override
  State<LinuxHealthScreen> createState() => _LinuxHealthScreenState();
}

class _LinuxHealthScreenState extends State<LinuxHealthScreen> {
  Device? _peer;
  LinuxHealthReport? _report;
  Object? _error;
  bool _loading = false;
  bool _waking = false, _cancelWake = false, _readyToConnect = false;
  String? _savedMac, _wakeStatus;
  WorkflowRun? _run;
  WorkflowHistory _history(Device peer) =>
      WorkflowHistory([widget.device.id, peer.id]);

  Future<void> _showHistory() async {
    final peer = _peer!;
    try {
      final entries = await _history(peer).read();
      if (!mounted || _peer != peer || _waking) return;
      await showModalBottomSheet<void>(
        context: context,
        showDragHandle: true,
        builder: (context) => SafeArea(
          child: ListView(
            shrinkWrap: true,
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 24),
            children: [
              Text(
                'Run history · ${peer.name}',
                style: Theme.of(context).textTheme.titleLarge,
              ),
              if (entries.isEmpty) const ListTile(title: Text('No runs yet')),
              for (final entry in entries)
                ExpansionTile(
                  tilePadding: EdgeInsets.zero,
                  title: Text(entry.split('\n').first),
                  subtitle: Text(entry.split('\n').last),
                  children: [
                    Align(
                      alignment: Alignment.centerLeft,
                      child: Text(entry.split('\n').skip(1).join('\n')),
                    ),
                  ],
                ),
            ],
          ),
        ),
      );
    } catch (_) {
      if (mounted) setState(() => _wakeStatus = 'Could not load run history.');
    }
  }

  ({String stage, String details, SshSession? session})? _desktopFailure;
  bool _checkingAccess = false;
  String? _accessStatus;
  PlasmaGreeterSetup? _greeterSetup;
  ({bool saved, bool remember})? _desktopAccess;

  List<Device> get _pcs => widget.peerDevices
      .where(
        (device) =>
            device.id != widget.device.id &&
            (device.shellStyle == 'windows' ||
                device.shellStyle == 'auto' ||
                device.commandProfile == 'cachyos'),
      )
      .toList();

  @override
  void initState() {
    super.initState();
    final pcs = _pcs;
    if (pcs.length == 1) _peer = pcs.single;
    _loadWakeMac();
    _refresh();
  }

  Future<void> _refresh() async {
    if (_loading || _waking) return;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final report = await fetchLinuxHealth(
        device: widget.device,
        session: widget.session,
        peer: _peer,
      );
      if (mounted) setState(() => _report = report);
    } catch (error) {
      if (mounted) setState(() => _error = error);
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  String get _wakeMac {
    if (_savedMac != null) return _savedMac!;
    if (_pcs.length != 1) return '';
    for (final command in widget.device.commands) {
      if (!command.command.contains('wakeonlan')) continue;
      for (final parameter in command.parameters) {
        if (parameter.key == 'mac') return parameter.defaultValue?.trim() ?? '';
      }
    }
    return '';
  }

  String _macKey(Device peer) => 'pi_wake_mac_${widget.device.id}_${peer.id}';

  Future<void> _loadWakeMac() async {
    final peer = _peer;
    if (peer == null) return;
    try {
      final prefs = await SharedPreferences.getInstance();
      final mac = prefs.getString(_macKey(peer));
      if (mounted && _peer?.id == peer.id) setState(() => _savedMac = mac);
    } catch (_) {
      /* Existing command defaults remain usable. */
    }
  }

  String? get _broadcast {
    final report = _report;
    if (report == null || !report.directLan) return null;
    try {
      return wakeBroadcast(report.value('pc_cidr'), report.value('pc_ip'));
    } catch (_) {
      return null;
    }
  }

  Future<void> _configureWake() async {
    final peer = _peer;
    if (peer == null) return;
    final form = GlobalKey<FormState>();
    final controller = TextEditingController(text: _wakeMac);
    final mac = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text('Wake ${peer.name}'),
        content: Form(
          key: form,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextFormField(
                controller: controller,
                autofocus: true,
                decoration: const InputDecoration(
                  labelText: 'PC Ethernet MAC address',
                  hintText: 'AA:BB:CC:DD:EE:FF',
                ),
                validator: (value) {
                  try {
                    normalizeWakeMac(value ?? '');
                    return null;
                  } catch (_) {
                    return 'Enter a valid Ethernet MAC address';
                  }
                },
              ),
              const SizedBox(height: 12),
              const Text(
                'Use the wired adapter connected to the switch. The broadcast address is calculated from the Pi’s current subnet each time.',
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () {
              if (form.currentState!.validate()) {
                Navigator.pop(context, normalizeWakeMac(controller.text));
              }
            },
            child: const Text('Save'),
          ),
        ],
      ),
    );
    if (mac == null || !mounted) return;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_macKey(peer), mac);
      if (mounted) setState(() => _savedMac = mac);
    } catch (e) {
      if (mounted) setState(() => _wakeStatus = 'Could not save MAC: $e');
    }
  }

  bool get _pcReachable =>
      _readyToConnect || _report?.value('pc_ssh') == 'reachable';

  bool get _canWake => _wakeMac.isNotEmpty && _broadcast != null;

  Future<void> _wake({bool openDesktop = false}) async {
    final peer = _peer;
    if (peer == null || _waking || _checkingAccess) return;
    final connect = widget.onConnectPeer;
    if (openDesktop && connect == null) return;
    final history = _history(peer);
    final mac = _wakeMac;
    late LinuxHealthReport report;
    SshSession? desktopSession;
    bool cancelled() => !mounted || _cancelWake;
    void status(String text) {
      if (!cancelled()) setState(() => _wakeStatus = text);
    }

    bool lostFocus() => !mounted || ModalRoute.of(context)?.isCurrent != true;
    final run = WorkflowRun(openDesktop ? 'Open desktop' : 'Wake PC', [
      WorkflowStep('Check Pi route', const Duration(seconds: 28), (
        stopped,
      ) async {
        status('Checking the Pi’s current LAN route…');
        final result = await fetchLinuxHealth(
          device: widget.device,
          session: widget.session,
          peer: peer,
        );
        if (!stopped()) report = result;
      }, retryTimeout: true),
      WorkflowStep('Reach the PC from the Pi', const Duration(seconds: 80), (
        stopped,
      ) async {
        final ready = await wakePcViaPi(
          report: report,
          peer: peer,
          session: widget.session,
          mac: mac,
          cancelled: () => stopped() || lostFocus(),
          onStatus: (text) {
            if (!stopped()) status(text);
          },
        );
        if (stopped()) return;
        if (lostFocus()) {
          _cancelWake = true;
          return;
        }
        if (!ready) {
          throw StateError(_wakeStatus ?? 'The PC did not respond over SSH.');
        }
        setState(() => _readyToConnect = true);
      }),
      if (openDesktop && connect != null) ...[
        WorkflowStep('Connect over SSH', const Duration(seconds: 60), (
          stopped,
        ) async {
          status('Connecting to ${peer.name}…');
          final session = await connect(peer);
          if (!stopped()) desktopSession = session;
        }),
        WorkflowStep('Sign in or unlock Plasma', const Duration(minutes: 2), (
          stopped,
        ) async {
          if (lostFocus()) {
            _cancelWake = true;
            return;
          }
          final prepared = await preparePlasmaDesktop(
            device: peer,
            session: desktopSession!,
            cancelled: () => stopped() || lostFocus(),
            onStatus: (text) {
              if (!stopped()) status(text);
            },
            allowFirstSignIn: true,
          );
          if (stopped()) return;
          if (prepared == PlasmaDesktopPreparation.cancelled || lostFocus()) {
            status('Desktop unlock canceled.');
            _cancelWake = true;
            return;
          }
          status(prepared.message);
        }),
        WorkflowStep('Launch Live desktop', const Duration(seconds: 5), (
          stopped,
        ) async {
          if (lostFocus()) {
            _cancelWake = true;
            return;
          }
          unawaited(
            Navigator.of(context).push<void>(
              MaterialPageRoute(
                builder: (_) => RemoteDesktopScreen(
                  device: peer,
                  session: desktopSession!,
                  startOnOpen: true,
                  onReconnect: () async {
                    await connect(peer);
                  },
                ),
              ),
            ),
          );
          _wakeStatus = null;
        }),
      ],
    ]);
    setState(() {
      _run = run;
      _waking = true;
      _cancelWake = false;
      _readyToConnect = false;
      _desktopFailure = null;
      _wakeStatus = null;
    });
    try {
      await run.run(
        cancelled: cancelled,
        changed: () {
          if (mounted) setState(() {});
        },
      );
    } catch (error) {
      if (cancelled()) return;
      final details = error is StateError ? error.message : '$error';
      setState(() {
        if (openDesktop) {
          _wakeStatus = null;
          _desktopFailure = (
            stage: run.stage,
            details: details,
            session: desktopSession,
          );
        } else {
          _wakeStatus = details;
        }
      });
    } finally {
      var saved = false;
      try {
        saved = await history.add(run);
      } catch (_) {
        // History storage must never change the outcome of a desktop action.
      }
      if (mounted) {
        setState(() {
          _waking = false;
          if (!saved) {
            _wakeStatus = '${_wakeStatus ?? ""} Run history unavailable.'
                .trim();
          }
        });
      }
    }
  }

  Future<void> _checkRemoteAccess() async {
    final peer = _peer;
    final connect = widget.onConnectPeer;
    if (peer == null ||
        connect == null ||
        _loading ||
        _waking ||
        _checkingAccess) {
      return;
    }
    setState(() {
      _checkingAccess = true;
      _accessStatus = null;
      _greeterSetup = null;
      _desktopAccess = null;
      _readyToConnect = false;
    });
    try {
      await _refresh();
      if (!mounted || ModalRoute.of(context)?.isCurrent != true) return;
      if (_error != null || !_pcReachable) {
        setState(
          () => _accessStatus = _error == null
              ? 'The Pi could not reach the PC’s SSH port.'
              : 'The Pi’s SSH reachability check did not complete.',
        );
        return;
      }
      final session = await connect(peer);
      if (!mounted || ModalRoute.of(context)?.isCurrent != true) return;
      final client = session.client;
      bool verified() =>
          session.isConnected &&
          session.deviceId == peer.id &&
          session.authenticatedUsername == peer.username &&
          session.hostKeyIdentity != null &&
          client != null &&
          identical(client, session.client);
      if (!verified()) {
        throw StateError('SSH host verification did not complete.');
      }
      final greeter = await checkPlasmaGreeterSetup(session);
      if (!mounted) return;
      if (!verified()) {
        throw StateError('SSH connection changed during the checks.');
      }
      setState(() => _greeterSetup = greeter);
      final access = await WaylandAccess.read(
        peer,
        session,
        WaylandAccessMode.desktop,
      );
      if (!mounted) return;
      if (!verified()) {
        throw StateError('SSH connection changed during the checks.');
      }
      setState(
        () => _desktopAccess = (
          saved: access.token != null,
          remember: access.remember,
        ),
      );
    } catch (_) {
      if (mounted) {
        setState(
          () => _accessStatus =
              'The PC checks did not complete over verified SSH.',
        );
      }
    } finally {
      if (mounted) setState(() => _checkingAccess = false);
    }
  }

  Widget _wakeControls() {
    final hasDesktop =
        _peer?.commandProfile == 'cachyos' && widget.onConnectPeer != null;
    final busy = _waking || _loading || _checkingAccess;
    final wake = busy || !_canWake ? null : () => _wake();
    final connect = _pcReachable && widget.onOpenPeer != null;

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (_desktopFailure case final failure?)
              DesktopRecovery(
                device: _peer!,
                session: failure.session,
                stage: failure.stage,
                details: failure.details,
                onRetry: () => _wake(openDesktop: true),
              )
            else if (hasDesktop)
              FilledButton.icon(
                onPressed: busy || (!_canWake && !_pcReachable)
                    ? null
                    : () => _wake(openDesktop: true),
                icon: const Icon(Icons.desktop_windows_outlined),
                label: Text(
                  _pcReachable ? 'Open desktop' : 'Wake & open desktop',
                  textAlign: TextAlign.center,
                ),
              ),
            if (hasDesktop) ...[
              const SizedBox(height: 8),
              FilledButton.tonalIcon(
                onPressed: wake,
                icon: const Icon(Icons.power_settings_new),
                label: const Text('Wake PC'),
              ),
            ] else
              FilledButton.icon(
                onPressed: wake,
                icon: const Icon(Icons.power_settings_new),
                label: const Text('Wake PC'),
              ),
            if (connect) ...[
              const SizedBox(height: 8),
              OutlinedButton.icon(
                onPressed: busy ? null : () => widget.onOpenPeer!(_peer!),
                icon: const Icon(Icons.link),
                label: const Text('Connect to PC'),
              ),
            ],
            if (_run case final run? when _waking) ...[
              const SizedBox(height: 12),
              for (var i = 0; i < run.steps.length; i++)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 4),
                  child: Row(
                    children: [
                      Icon(
                        switch (run.states[i]) {
                          WorkflowState.complete => Icons.check_circle_outline,
                          WorkflowState.running =>
                            Icons.arrow_circle_right_outlined,
                          WorkflowState.waiting => Icons.circle_outlined,
                          WorkflowState.cancelled => Icons.cancel_outlined,
                          _ => Icons.error_outline,
                        },
                        size: 20,
                        semanticLabel: run.states[i].name,
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          run.steps[i].label +
                              (run.attempts[i] > 1 ? ' · Retry' : ''),
                        ),
                      ),
                    ],
                  ),
                ),
            ],
            if (_waking) ...[
              const SizedBox(height: 8),
              TextButton(
                onPressed: _cancelWake
                    ? null
                    : () => setState(() {
                        _cancelWake = true;
                        _wakeStatus = 'Stopped waiting. The PC may still wake if the packet was already sent.';
                      }),
                child: const Text('Stop waiting'),
              ),
            ],
            if (_waking)
              const Padding(
                padding: EdgeInsets.only(top: 12),
                child: LinearProgressIndicator(),
              ),
            if (_wakeStatus != null)
              Padding(
                padding: const EdgeInsets.only(top: 10),
                child: Semantics(liveRegion: true, child: Text(_wakeStatus!)),
              ),
            const SizedBox(height: 8),
            const Divider(),
            ListTile(
              contentPadding: EdgeInsets.zero,
              enabled: !_waking && !_checkingAccess,
              leading: const Icon(Icons.settings_ethernet),
              title: const Text('Wake setup'),
              subtitle: Text(
                _wakeMac.isEmpty
                    ? 'Save the PC’s Ethernet MAC'
                    : 'Ethernet MAC: $_wakeMac',
              ),
              trailing: const Icon(Icons.chevron_right),
              onTap: _waking || _checkingAccess ? null : _configureWake,
            ),
            if (hasDesktop)
              ListTile(
                contentPadding: EdgeInsets.zero,
                enabled: !busy,
                leading: const Icon(Icons.fact_check_outlined),
                title: const Text('Check remote access'),
                trailing: const Icon(Icons.chevron_right),
                onTap: busy ? null : _checkRemoteAccess,
              ),
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: const Icon(Icons.history),
              title: const Text('Run history'),
              trailing: const Icon(Icons.chevron_right),
              onTap: busy ? null : _showHistory,
            ),
            if (_checkingAccess) const LinearProgressIndicator(),
            if (_accessStatus case final message?)
              Semantics(liveRegion: true, child: Text(message)),
            if (_greeterSetup case final setup?)
              _resultRow(context, 'First sign-in helper', switch (setup) {
                PlasmaGreeterSetup.available =>
                  'Installed · SSH permission found',
                PlasmaGreeterSetup.missing => 'Missing',
                PlasmaGreeterSetup.permissionUnconfirmed =>
                  'SSH permission unconfirmed',
              }, good: setup == PlasmaGreeterSetup.available),
            if (_desktopAccess case final access?)
              _resultRow(
                context,
                'Live desktop approval',
                access.saved
                    ? 'Saved on this phone'
                    : access.remember
                    ? 'Waiting for KDE approval'
                    : 'Not configured',
                good: access.saved,
                detail: access.saved
                    ? 'KDE validates the approval when you start Live desktop.'
                    : null,
              ),
          ],
        ),
      ),
    );
  }

  Widget _sectionTitle(BuildContext context, String title, IconData icon) =>
      Padding(
        padding: const EdgeInsets.fromLTRB(4, 20, 4, 8),
        child: Row(
          children: [
            Icon(icon, color: Theme.of(context).colorScheme.primary),
            const SizedBox(width: 10),
            Expanded(
              child: Semantics(
                header: true,
                child: Text(
                  title,
                  style: Theme.of(context).textTheme.titleMedium,
                ),
              ),
            ),
          ],
        ),
      );

  Widget _resultRow(
    BuildContext context,
    String title,
    String value, {
    bool? good,
    String? detail,
  }) {
    final theme = Theme.of(context);
    final valueStyle = theme.textTheme.bodyMedium?.copyWith(
      color: switch (good) {
        true => theme.colorScheme.primary,
        false => theme.colorScheme.error,
        null => theme.colorScheme.onSurfaceVariant,
      },
      fontWeight: good == null ? null : FontWeight.w600,
    );
    return LayoutBuilder(
      builder: (context, constraints) {
        final stack =
            constraints.maxWidth < MediaQuery.textScalerOf(context).scale(420);
        return ListTile(
          title: Text(title),
          subtitle: stack
              ? Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(value, style: valueStyle),
                    if (detail != null) Text(detail),
                  ],
                )
              : detail == null
              ? null
              : Text(detail),
          trailing: stack
              ? null
              : ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 190),
                  child: Text(
                    value,
                    textAlign: TextAlign.end,
                    style: valueStyle,
                  ),
                ),
        );
      },
    );
  }

  String _toolState(String key) =>
      _report?.value(key) == 'yes' ? 'Available' : 'Missing';

  String _formatTemperature(String raw) {
    final temp = double.tryParse(raw);
    if (temp == null) return raw == 'unavailable' ? 'Not reported' : raw;
    return '${temp.toStringAsFixed(1)} °C';
  }

  @override
  Widget build(BuildContext context) {
    final report = _report;
    final pcs = _pcs;
    final isDesktop = widget.device.commandProfile == 'cachyos';
    return Scaffold(
      appBar: AppBar(
        title: Text(
          isDesktop ? 'Network & system health' : 'Network & Pi health',
        ),
        actions: [
          IconButton(
            tooltip: 'Refresh checks',
            onPressed: _loading || _waking || _checkingAccess ? null : _refresh,
            icon: const Icon(Icons.refresh),
          ),
        ],
      ),
      body: SafeArea(
        child: RefreshIndicator(
          onRefresh: () async {
            if (!_checkingAccess) await _refresh();
          },
          child: ListView(
            physics: const AlwaysScrollableScrollPhysics(),
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 28),
            children: [
              ListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(
                  'Phone → ${widget.device.name} · ${widget.session.connectionRoute ?? 'SSH'}',
                ),
                subtitle: Text(
                  'Connected address: ${widget.session.connectedHost ?? widget.device.host}\nSaved LAN: ${widget.device.localHost.isEmpty ? 'Not configured' : widget.device.localHost}',
                ),
              ),
              if (pcs.isNotEmpty) ...[
                const SizedBox(height: 14),
                DropdownButtonFormField<Device>(
                  initialValue: _peer,
                  decoration: const InputDecoration(
                    labelText: 'Target PC',
                    border: OutlineInputBorder(),
                  ),
                  isExpanded: true,
                  items: [
                    for (final device in pcs)
                      DropdownMenuItem(value: device, child: Text(device.name)),
                  ],
                  onChanged: _loading || _waking || _checkingAccess
                      ? null
                      : (peer) {
                          setState(() {
                            _peer = peer;
                            _report = null;
                            _savedMac = null;
                            _wakeStatus = null;
                            _desktopFailure = null;
                            _readyToConnect = false;
                            _accessStatus = null;
                            _greeterSetup = null;
                            _desktopAccess = null;
                          });
                          _loadWakeMac();
                          _refresh();
                        },
                ),
                if (_peer != null) ...[
                  _sectionTitle(context, 'PC actions', Icons.desktop_windows),
                  _wakeControls(),
                ],
              ] else if (!isDesktop) ...[
                const SizedBox(height: 14),
                const Card(
                  child: Padding(
                    padding: EdgeInsets.all(16),
                    child: Text(
                      'Add the PC as a saved device to test reachability from the Pi.',
                    ),
                  ),
                ),
              ],
              if (_loading) ...[
                const SizedBox(height: 16),
                const LinearProgressIndicator(),
                const SizedBox(height: 8),
                const Text('Checking the device and network…'),
              ],
              if (_error != null)
                Card(
                  child: Padding(
                    padding: const EdgeInsets.all(16),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'Health check failed',
                          style: TextStyle(
                            color: Theme.of(context).colorScheme.error,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        const SizedBox(height: 6),
                        SelectableText('$_error'),
                        Align(
                          alignment: Alignment.centerRight,
                          child: TextButton.icon(
                            onPressed: _loading ? null : _refresh,
                            icon: const Icon(Icons.refresh),
                            label: const Text('Try again'),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              if (report != null) ...[
                _sectionTitle(context, 'Network path', Icons.router_outlined),
                Text(
                  'Checks run from the connected device. The SSH port can respond even when ping is blocked.',
                  style: Theme.of(context).textTheme.bodyMedium,
                ),
                const SizedBox(height: 8),
                Card(
                  clipBehavior: Clip.antiAlias,
                  child: Column(
                    children: [
                      _resultRow(
                        context,
                        'Default router',
                        report.value('gateway', 'none'),
                        good: report.value('router') == 'reachable'
                            ? true
                            : report.value('router') == 'no_ping_reply'
                            ? null
                            : false,
                        detail:
                            '${report.value('adapter')} · ${report.value('local_ip')}',
                      ),
                      const Divider(height: 1, indent: 16),
                      _resultRow(
                        context,
                        'Router response',
                        switch (report.value('router')) {
                          'reachable' => 'Reachable',
                          'no_ping_reply' => 'No ping reply',
                          _ => 'No default route',
                        },
                        good: report.value('router') == 'reachable'
                            ? true
                            : report.value('router') == 'no_ping_reply'
                            ? null
                            : false,
                      ),
                      const Divider(height: 1, indent: 16),
                      _resultRow(
                        context,
                        'DNS',
                        report.value('dns') == 'reachable'
                            ? 'Working'
                            : 'Unavailable',
                        good: report.value('dns') == 'reachable',
                      ),
                      const Divider(height: 1, indent: 16),
                      _resultRow(
                        context,
                        'Internet access',
                        report.value('internet') == 'reachable'
                            ? 'Working'
                            : 'Unavailable',
                        good: report.value('internet') == 'reachable',
                      ),
                    ],
                  ),
                ),
                if (_peer != null) ...[
                  _sectionTitle(context, 'PC access', Icons.desktop_windows),
                  Card(
                    clipBehavior: Clip.antiAlias,
                    child: Column(
                      children: [
                        _resultRow(
                          context,
                          'Network route',
                          '${report.value('pc_ip')} · ${report.value('pc_route')}',
                        ),
                        _resultRow(
                          context,
                          'Direct Pi → PC access',
                          report.directLan
                              ? (report.pcReachable
                                    ? 'Reachable on LAN'
                                    : 'No response on LAN')
                              : report.value('pc_route_kind') == 'overlay'
                              ? 'Via VPN / overlay'
                              : 'No direct LAN route',
                          good: report.directLan && report.pcReachable
                              ? true
                              : null,
                          detail:
                              'Gateway: ${report.value('pc_gateway', 'none')}',
                        ),
                        const Divider(height: 1, indent: 16),
                        _resultRow(
                          context,
                          'Ping',
                          report.value('pc_ping') == 'reachable'
                              ? 'Responding'
                              : 'No reply',
                          good: report.value('pc_ping') == 'reachable'
                              ? true
                              : null,
                        ),
                        const Divider(height: 1, indent: 16),
                        _resultRow(
                          context,
                          'SSH port ${_peer!.port}',
                          report.value('pc_ssh') == 'reachable'
                              ? 'Reachable'
                              : 'No response',
                          good: report.value('pc_ssh') == 'reachable',
                          detail: report.value('pc_ssh') == 'unreachable'
                              ? 'PC may be asleep, SSH may be stopped, or a firewall may block the port.'
                              : null,
                        ),
                        const Divider(height: 1, indent: 16),
                        _resultRow(
                          context,
                          'Wake-on-LAN route',
                          report.value('wol_tool') == 'installed'
                              ? report.value('pc_broadcast', 'unavailable')
                              : 'Install wakeonlan',
                          good:
                              report.value('wol_tool') == 'installed' &&
                              report.value('pc_broadcast') != 'unavailable' &&
                              RegExp(
                                r'^(?:[0-9A-Fa-f]{2}[:-]){5}[0-9A-Fa-f]{2}$',
                              ).hasMatch(_wakeMac),
                          detail: report.value('pc_broadcast') == 'unavailable'
                              ? 'No LAN broadcast address found on the route to this PC.'
                              : _wakeMac.isEmpty
                              ? 'Save the PC Ethernet MAC using Wake setup.'
                              : 'Adapter ${report.value('pc_route').split(' · ').first} · MAC $_wakeMac',
                        ),
                      ],
                    ),
                  ),
                ],
                _sectionTitle(
                  context,
                  isDesktop ? 'System health' : 'Pi health',
                  Icons.memory_outlined,
                ),
                Card(
                  clipBehavior: Clip.antiAlias,
                  child: Column(
                    children: [
                      _resultRow(
                        context,
                        'CPU temperature',
                        _formatTemperature(report.value('cpu_temp')),
                        good: double.tryParse(report.value('cpu_temp')) == null
                            ? null
                            : double.parse(report.value('cpu_temp')) < 80,
                      ),
                      if (double.tryParse(report.value('cpu_temp')) != null &&
                          double.parse(report.value('cpu_temp')) >= 80)
                        const Padding(
                          padding: EdgeInsets.fromLTRB(16, 0, 16, 12),
                          child: Text(
                            'High temperature may cause the Pi to throttle.',
                          ),
                        ),
                      const Divider(height: 1, indent: 16),
                      _resultRow(
                        context,
                        'Undervoltage',
                        report.value('throttled') == 'unavailable'
                            ? 'Not reported'
                            : report.hasUndervoltage
                            ? 'Detected'
                            : 'No current or recorded warning',
                        good: report.value('throttled') == 'unavailable'
                            ? null
                            : !report.hasUndervoltage,
                        detail: report.value('throttled') == 'unavailable'
                            ? 'Install raspberrypi-utils for vcgencmd.'
                            : report.hasThrottling
                            ? 'Throttling has also been recorded (throttled=${report.value('throttled')}).'
                            : null,
                      ),
                      const Divider(height: 1, indent: 16),
                      _resultRow(
                        context,
                        'Available memory',
                        report.value('memory_free'),
                      ),
                      const Divider(height: 1, indent: 16),
                      _resultRow(
                        context,
                        'System storage',
                        report.value('disk'),
                      ),
                      if (int.tryParse(report.value('disk_used')) != null &&
                          int.parse(report.value('disk_used')) >= 90)
                        const Padding(
                          padding: EdgeInsets.fromLTRB(16, 0, 16, 12),
                          child: Text(
                            'Storage is almost full. Remove old files or expand the filesystem.',
                          ),
                        ),
                      const Divider(height: 1, indent: 16),
                      _resultRow(context, 'Uptime', report.value('uptime')),
                    ],
                  ),
                ),
                _sectionTitle(
                  context,
                  'Remote capabilities',
                  Icons.build_outlined,
                ),
                Card(
                  clipBehavior: Clip.antiAlias,
                  child: Column(
                    children: [
                      _resultRow(
                        context,
                        'Camera streaming · ffmpeg',
                        _toolState('tool_ffmpeg'),
                        good: _report?.value('tool_ffmpeg') == 'yes',
                        detail: _report?.value('tool_ffmpeg') == 'no'
                            ? 'Install with: sudo apt install ffmpeg'
                            : null,
                      ),
                      const Divider(height: 1, indent: 16),
                      _resultRow(
                        context,
                        'Screenshot capture',
                        (report.value('tool_scrot') == 'yes' ||
                                report.value('tool_grim') == 'yes' ||
                                report.value('tool_gnome-screenshot') == 'yes')
                            ? 'Available'
                            : 'Missing',
                        good:
                            report.value('tool_scrot') == 'yes' ||
                            report.value('tool_grim') == 'yes' ||
                            report.value('tool_gnome-screenshot') == 'yes',
                        detail:
                            report.value('tool_scrot') == 'no' &&
                                report.value('tool_grim') == 'no'
                            ? 'Install scrot for X11 or grim for Wayland: sudo apt install scrot'
                            : null,
                      ),
                      const Divider(height: 1, indent: 16),
                      _resultRow(
                        context,
                        'Bluetooth controls',
                        _toolState('tool_bluetoothctl'),
                        good: report.value('tool_bluetoothctl') == 'yes',
                        detail: report.value('tool_bluetoothctl') == 'no'
                            ? 'Install with: sudo apt install bluez'
                            : null,
                      ),
                      const Divider(height: 1, indent: 16),
                      _resultRow(
                        context,
                        'NetworkManager controls',
                        _toolState('tool_nmcli'),
                        good: report.value('tool_nmcli') == 'yes',
                      ),
                      const Divider(height: 1, indent: 16),
                      _resultRow(
                        context,
                        'USB inventory · lsusb',
                        _toolState('tool_lsusb'),
                        good: report.value('tool_lsusb') == 'yes',
                        detail: report.value('tool_lsusb') == 'no'
                            ? 'Install with: sudo apt install usbutils'
                            : null,
                      ),
                      const Divider(height: 1, indent: 16),
                      _resultRow(
                        context,
                        'Camera device access',
                        switch (report.value('video_access')) {
                          'available' => 'Available',
                          'permission_denied' => 'Permission denied',
                          _ => 'No camera device',
                        },
                        good: report.value('video_access') == 'available'
                            ? true
                            : report.value('video_access') ==
                                  'permission_denied'
                            ? false
                            : null,
                        detail:
                            report.value('video_access') == 'permission_denied'
                            ? 'Grant the SSH user video device access, then reconnect.'
                            : null,
                      ),
                      const Divider(height: 1, indent: 16),
                      _resultRow(
                        context,
                        'Audio device access',
                        switch (report.value('audio_access')) {
                          'available' => 'Available',
                          'permission_denied' => 'Permission denied',
                          _ => 'No audio device',
                        },
                        good: report.value('audio_access') == 'available'
                            ? true
                            : report.value('audio_access') ==
                                  'permission_denied'
                            ? false
                            : null,
                        detail:
                            report.value('audio_access') == 'permission_denied'
                            ? 'Grant the SSH user audio device access, then reconnect.'
                            : null,
                      ),
                    ],
                  ),
                ),
              ],
              if (!_loading && report == null && _error == null)
                const Center(child: Text('Pull down to run the health check.')),
            ],
          ),
        ),
      ),
    );
  }
}
