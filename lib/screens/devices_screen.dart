import 'package:flutter/material.dart';

import 'infrastructure_screen.dart';
import '../services/infrastructure.dart';

import 'add_device_screen.dart';
import 'discover_devices_screen.dart';
import 'controls_screen.dart';
import '../models/device.dart';
import '../services/app_settings.dart';
import '../services/device_storage.dart';
import '../services/device_discovery.dart';
import 'settings_screen.dart';
import '../widgets/app_update_banner.dart';

import '../ssh/ssh_session.dart';
import '../ssh/ssh_session_manager.dart';

import '../devices/delete_device_dialog.dart';
import '../devices/device_card.dart';
import '../devices/device_connection_service.dart';
import '../devices/device_lifecycle_controller.dart';
import '../devices/host_key_dialogs.dart';
import '../devices/install_identity_dialog.dart';

class DevicesScreen extends StatefulWidget {
  const DevicesScreen({super.key, this.infrastructure = false});

  final bool infrastructure;

  @override
  State<DevicesScreen> createState() => _DevicesScreenState();
}

class _DevicesScreenState extends State<DevicesScreen> {
  final _discoverySnapshot = DiscoverySnapshot();
  final DeviceStorage _deviceStorage = DeviceStorage();

  final DeviceConnectionService _connectionService = DeviceConnectionService();

  final HostKeyDialogs _hostKeyDialogs = HostKeyDialogs();

  late final DeviceLifecycleController _lifecycleController;

  List<Device> _devices = [];
  Set<String> _archivedIds = {};
  bool _archiveChanging = false;
  List<Device> get _activeDevices =>
      _devices.where((device) => !_archivedIds.contains(device.id)).toList();

  bool _loading = true;

  //
  // Connection/reconnection state is tracked per device.
  //
  // One device reconnecting must never block another
  // connected device from being opened or used.
  //
  final Set<String> _connectingDeviceIds = <String>{};

  String? _error;

  bool _isConnecting(String deviceId) {
    return _connectingDeviceIds.contains(deviceId);
  }

  @override
  void initState() {
    super.initState();

    _lifecycleController = DeviceLifecycleController(
      devicesProvider: () => _activeDevices,

      //
      // Reconnects are no longer globally blocked by
      // another device connecting. _connectDevice()
      // prevents duplicate attempts for the same device.
      //
      reconnectBlocked: () => _loading,

      reconnectDevice: (device) async {
        await _connectDevice(device, openControls: false, reconnecting: true);
      },
    );

    _lifecycleController.start();

    _loadDevices();

    //
    // Verify any manager-owned sessions that
    // may already exist.
    //
    sshSessions.healthCheckAll();
  }

  @override
  void dispose() {
    _lifecycleController.stop();

    super.dispose();
  }

  Future<void> _loadDevices() async {
    try {
      final saved = await _deviceStorage.loadDevices(includeArchived: true);
      final archived = await _deviceStorage.archivedIds();

      if (!mounted) {
        return;
      }

      setState(() {
        _devices = saved;
        _archivedIds = archived;

        _loading = false;
      });
    } catch (e) {
      if (!mounted) {
        return;
      }

      setState(() {
        _loading = false;

        _error = e.toString();
      });
    }
  }

  Future<void> _saveDevices() async {
    await _deviceStorage.saveDevices(_devices);
  }

  Future<void> _discoverDevices() async {
    final device = await Navigator.of(context).push<Device>(
      MaterialPageRoute(
        builder: (_) => DiscoverDevicesScreen(
          savedDevices: _devices,
          snapshot: _discoverySnapshot,
        ),
      ),
    );
    if (device == null || !mounted) return;
    setState(() => _devices = [..._devices, device]);
    await _saveDevices();
  }

  Future<void> _chooseAddDevice() async {
    final discover = await showModalBottomSheet<bool>(
      context: context,
      showDragHandle: true,
      useSafeArea: true,
      builder: (sheetContext) => SafeArea(
        top: false,
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              ListTile(
                leading: const Icon(Icons.radar),
                title: const Text('Discover devices'),
                subtitle: const Text('Find devices on LAN and Tailscale'),
                onTap: () => Navigator.pop(sheetContext, true),
              ),
              ListTile(
                leading: const Icon(Icons.add),
                title: const Text('Add manually'),
                subtitle: const Text('Enter a host and SSH account'),
                onTap: () => Navigator.pop(sheetContext, false),
              ),
            ],
          ),
        ),
      ),
    );
    if (!mounted || discover == null) return;
    if (discover) {
      await _discoverDevices();
    } else {
      await _addDevice();
    }
  }

  Future<void> _addDevice() async {
    final device = await Navigator.of(
      context,
    ).push<Device>(MaterialPageRoute(builder: (_) => const AddDeviceScreen()));

    if (device == null) {
      return;
    }

    setState(() {
      _devices = [..._devices, device];
    });

    await _saveDevices();
  }

  Future<void> _editDevice(Device device) async {
    final updated = await Navigator.of(context).push<Device>(
      MaterialPageRoute(builder: (_) => AddDeviceScreen(device: device)),
    );

    if (updated == null) {
      return;
    }

    //
    // Editing a device can change:
    //
    // - hostname
    // - IP
    // - port
    // - username
    // - authentication
    // - shell type
    //
    // Therefore only THIS device's existing
    // SSH session and terminal are discarded.
    //
    // Other devices remain connected.
    //
    sshSessions.remove(device.id);

    _connectingDeviceIds.remove(device.id);

    final index = _devices.indexWhere((item) => item.id == device.id);

    if (index == -1) {
      return;
    }

    setState(() {
      final copy = [..._devices];

      copy[index] = updated;

      _devices = copy;
    });

    await _saveDevices();
  }

  Future<void> _archiveDevice(Device device, bool archived) async {
    if (_archiveChanging || _isConnecting(device.id)) return;
    if (archived && sshSessions.isConnected(device.id)) {
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: Text('Archive ${device.name}?'),
          content: const Text(
            'Wirehelm will disconnect this device and keep its saved settings.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('Archive'),
            ),
          ],
        ),
      );
      if (confirmed != true || !mounted) return;
    }
    setState(() => _archiveChanging = true);
    try {
      await _deviceStorage.setArchived(device.id, archived);
      if (archived) sshSessions.remove(device.id);
      if (!mounted) return;
      setState(() {
        if (archived) {
          _archivedIds.add(device.id);
        } else {
          _archivedIds.remove(device.id);
        }
      });
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            archived ? '${device.name} archived' : '${device.name} restored',
          ),
        ),
      );
    } catch (_) {
      if (mounted) {
        setState(() => _error = 'Could not update the device archive.');
      }
    } finally {
      if (mounted) setState(() => _archiveChanging = false);
    }
  }

  Future<void> _openArchive() async {
    await showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (context) => SafeArea(
        child: ListView(
          shrinkWrap: true,
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
          children: [
            Text(
              'Archived devices',
              style: Theme.of(context).textTheme.titleLarge,
            ),
            const SizedBox(height: 8),
            if (!_devices.any((d) => _archivedIds.contains(d.id)))
              const Text('No archived devices'),
            for (final device in _devices.where(
              (d) => _archivedIds.contains(d.id),
            ))
              ListTile(
                leading: const Icon(Icons.computer),
                title: Text(device.name),
                trailing: TextButton(
                  onPressed: () {
                    Navigator.pop(context);
                    _archiveDevice(device, false);
                  },
                  child: const Text('Restore'),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Future<void> _deleteDevice(Device device) async {
    final confirmed = await showDeleteDeviceDialog(
      context: context,

      device: device,
    );

    if (!confirmed || !mounted) {
      return;
    }

    //
    // Remove only this device's SSH session.
    //
    // Any PC/Pi/other sessions continue.
    //
    sshSessions.remove(device.id);

    _connectingDeviceIds.remove(device.id);

    setState(() {
      _devices = _devices.where((item) => item.id != device.id).toList();
    });

    await _saveDevices();
  }

  Future<void> _disconnectDevice(Device device) async {
    final session = sshSessions.existingSession(device.id);

    if (session == null || !session.isConnected) {
      return;
    }

    //
    // Explicit disconnect:
    //
    // - closes only this device
    // - destroys its persistent terminal
    // - clears terminal scrollback
    // - leaves all other SSH sessions alive
    //
    session.disconnect();

    if (mounted) {
      setState(() {});
    }
  }

  Future<void> _updateDevice(Device updatedDevice) async {
    final index = _devices.indexWhere(
      (device) => device.id == updatedDevice.id,
    );

    if (index == -1) {
      return;
    }

    setState(() {
      final copy = [..._devices];

      copy[index] = updatedDevice;

      _devices = copy;
    });

    await _saveDevices();
  }

  Future<void> _openDevice(Device device) async {
    //
    // Only this device is blocked while it is already
    // connecting/reconnecting. Other devices remain usable.
    //
    if (_isConnecting(device.id)) {
      return;
    }

    setState(() {
      _error = null;
    });

    // Open immediately; ControlsScreen owns the first connection attempt and
    // can render its progress instead of blocking navigation on an SSH probe.
    await _showControls(device);
  }

  Future<void> _connectDevice(
    Device device, {
    bool openControls = true,
    bool reconnecting = false,
    bool reportFailure = false,
  }) async {
    final savedIndex = _devices.indexWhere((item) => item.id == device.id);
    if (savedIndex >= 0) device = _devices[savedIndex];
    if (!mounted || _isConnecting(device.id)) {
      return;
    }

    setState(() {
      _connectingDeviceIds.add(device.id);

      _error = null;
    });

    final session = sshSessions.sessionFor(device.id);

    try {
      await _connectionService.connect(
        device,

        targetSession: session,

        onLocalHostFound: (host) => _updateLocalHost(device.id, host),

        verifyHostKey: (targetDevice, keyType, fingerprint) {
          return _hostKeyDialogs.verifyHostKey(
            context: context,

            device: targetDevice,

            keyType: keyType,

            fingerprintBytes: fingerprint,
          );
        },
      );

      if (!mounted) {
        return;
      }

      setState(() {
        _connectingDeviceIds.remove(device.id);
      });

      if (openControls) {
        await _showControls(device);
      }
    } catch (e) {
      if (!mounted) {
        return;
      }

      setState(() {
        _connectingDeviceIds.remove(device.id);

        _error = reconnecting
            ? 'Reconnect failed for ${device.name}: $e'
            : 'Connection failed for ${device.name}: $e';
      });
      if (reportFailure) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(_error!)));
      }
    }
  }

  Future<SshSession> _connectPeer(Device peer) async {
    final session = sshSessions.sessionFor(peer.id);
    if (!session.isConnected || !await session.healthCheck()) {
      await _connectDevice(peer, openControls: false);
    }
    if (!session.isConnected || session.deviceId != peer.id) {
      throw StateError(_error ?? 'Could not connect to ${peer.name}.');
    }
    return session;
  }

  Future<void> _showControls(Device device) async {
    final session = sshSessions.sessionFor(device.id);

    await Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => ControlsScreen(
          device: device,

          session: session,

          autoConnectOnOpen: true,

          peerDevices: _activeDevices
              .where((item) => item.id != device.id)
              .toList(),
          onConnectPeer: _connectPeer,
          onOpenPeer: (peer) => _showControls(
            _devices.firstWhere(
              (item) => item.id == peer.id,
              orElse: () => peer,
            ),
          ),

          onConnect: () =>
              _connectDevice(device, openControls: false, reportFailure: true),

          onFindOnLan: () => _findLocalHost(device),

          onDeviceUpdated: _updateDevice,
        ),
      ),
    );

    //
    // The controls page may itself have
    // disconnected this device.
    //
    // Don't health-check a deliberately
    // disconnected session.
    //
    if (session.isConnected) {
      await session.healthCheck();
    }

    if (mounted) {
      setState(() {});
    }
  }

  Future<String?> _findLocalHost(Device device) async {
    final host = await _connectionService.discoverLocalHost(device);
    if (host != null) await _updateLocalHost(device.id, host);
    return host;
  }

  Future<void> _updateLocalHost(String deviceId, String host) async {
    final index = _devices.indexWhere((item) => item.id == deviceId);
    if (index < 0) return;
    final updated = _devices[index].copyWith(localHost: host);
    final copy = [..._devices]..[index] = updated;
    if (mounted) setState(() => _devices = copy);
    await _deviceStorage.saveDevices(copy);
  }

  Future<void> _installIdentity(Device device) async {
    final session = sshSessions.existingSession(device.id);

    final connected =
        session != null && session.isConnected && session.deviceId == device.id;

    if (!connected) {
      if (!mounted) {
        return;
      }

      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Connect to the device first.')),
      );

      return;
    }

    final result = await showDialog<InstallIdentityDialogResult>(
      context: context,

      barrierDismissible: false,

      builder: (dialogContext) {
        return InstallIdentityDialog(device: device, session: session);
      },
    );

    if (!mounted || result == null) {
      return;
    }

    final message = result.alreadyInstalled
        ? '${result.identity.name} is already installed.'
        : '${result.identity.name} installed successfully.';

    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text(
            '$message\n'
            '${result.target}',
          ),
        ),
      );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text(widget.infrastructure ? 'Infrastructure' : 'Devices'),

        actions: [
          if (!widget.infrastructure)
            IconButton(
              tooltip: 'Archived devices',
              onPressed: _openArchive,
              icon: const Icon(Icons.archive_outlined),
            ),
          if (!widget.infrastructure)
            IconButton(
              tooltip: 'Infrastructure',
              onPressed: () => Navigator.of(context).push(
                MaterialPageRoute(
                  builder: (_) => const DevicesScreen(infrastructure: true),
                ),
              ),
              icon: const Icon(Icons.monitor_heart_outlined),
            ),
          IconButton(
            tooltip: 'Settings',

            icon: const Icon(Icons.settings),

            onPressed: () {
              Navigator.of(
                context,
              ).push(MaterialPageRoute(builder: (_) => const SettingsScreen()));
            },
          ),
        ],
      ),

      //
      // Adding/editing another device is unrelated
      // to a reconnect attempt already running.
      //
      floatingActionButton: FloatingActionButton.extended(
        onPressed: _chooseAddDevice,
        icon: const Icon(Icons.add),
        label: const Text('Add device'),
      ),

      body: AnimatedBuilder(
        animation: Listenable.merge([sshSessions, appSettings]),

        builder: (context, _) {
          if (_loading) {
            return const Center(child: CircularProgressIndicator());
          }

          if (widget.infrastructure) {
            final hosts = _activeDevices.where((d) => d.supportsLocalModel);
            return ListView(
              padding: const EdgeInsets.all(16),
              children: [
                if (hosts.isEmpty)
                  const Text('Add a Linux PC or Raspberry Pi to start.'),
                for (final host in hosts)
                  Card.filled(
                    child: ListTile(
                      leading: const Icon(Icons.monitor_heart_outlined),
                      title: Text(host.name),
                      subtitle: Text(
                        _isConnecting(host.id)
                            ? 'Connecting…'
                            : sshSessions.isConnected(host.id)
                            ? 'Connected'
                            : 'Connect to inspect',
                      ),
                      trailing: const Icon(Icons.chevron_right),
                      onTap: _isConnecting(host.id)
                          ? null
                          : () async {
                              if (!sshSessions.isConnected(host.id)) {
                                await _connectDevice(host, openControls: false);
                              }
                              if (!context.mounted ||
                                  !sshSessions.isConnected(host.id) ||
                                  ModalRoute.of(context)?.isCurrent != true) {
                                return;
                              }
                              await Navigator.push(
                                context,
                                MaterialPageRoute(
                                  builder: (_) => InfrastructureScreen(
                                    api: Infrastructure(
                                      host,
                                      sshSessions.sessionFor(host.id),
                                    ),
                                  ),
                                ),
                              );
                            },
                    ),
                  ),
              ],
            );
          }
          final devices = _activeDevices;
          if (devices.isEmpty) {
            return const Center(child: Text('No devices yet'));
          }

          return Column(
            children: [
              const AppUpdateBanner(),
              Expanded(
                child: ListView.builder(
                  padding: const EdgeInsets.fromLTRB(16, 16, 16, 100),

                  itemCount: devices.length,

                  itemBuilder: (context, index) {
                    final device = devices[index];

                    final connected = sshSessions.isConnected(device.id);

                    //
                    // Connection state belongs to this
                    // device only.
                    //
                    final connecting = _isConnecting(device.id);

                    return DeviceCard(
                      device: device,

                      connected: connected,

                      connecting: connecting,

                      //
                      // Only the device currently attempting
                      // a connection is disabled.
                      //
                      // Another already-connected device remains
                      // fully tappable while this happens.
                      //
                      interactionDisabled: connecting,

                      showConnectionEndpoint:
                          appSettings.showConnectionEndpoint,

                      installIdentityEnabled: connected && !connecting,

                      onOpen: () {
                        _openDevice(device);
                      },

                      onEdit: () {
                        _editDevice(device);
                      },

                      onInstallIdentity: () {
                        _installIdentity(device);
                      },

                      onDisconnect: () {
                        _disconnectDevice(device);
                      },

                      onArchive: _archiveChanging
                          ? null
                          : () => _archiveDevice(device, true),

                      onDelete: () {
                        _deleteDevice(device);
                      },
                    );
                  },
                ),
              ),
            ],
          );
        },
      ),

      bottomNavigationBar: _error == null
          ? null
          : SafeArea(
              child: Padding(
                padding: const EdgeInsets.all(12),

                child: Text(
                  _error!,

                  textAlign: TextAlign.center,

                  style: const TextStyle(color: Colors.redAccent),
                ),
              ),
            ),
    );
  }
}
