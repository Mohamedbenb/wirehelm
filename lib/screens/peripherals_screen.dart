import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'buds_diagnostics_screen.dart';

class PeripheralsScreen extends StatelessWidget {
  const PeripheralsScreen({super.key});

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Peripherals')),
    body: ListView(
      padding: const EdgeInsets.all(16),
      children: [
        Text('Audio devices', style: Theme.of(context).textTheme.titleMedium),
        const SizedBox(height: 8),
        Card.filled(
          child: Column(
            children: [
              ListTile(
                leading: const CircleAvatar(
                  child: Icon(Icons.headphones_outlined),
                ),
                title: const Text('Redmi Buds 6 Active'),
                subtitle: const Text('Gestures, batteries and firmware'),
                trailing: const Icon(Icons.chevron_right),
                onTap: () => Navigator.of(context).push(
                  MaterialPageRoute(builder: (_) => const RedmiBudsScreen()),
                ),
              ),
              const Divider(height: 1, indent: 16, endIndent: 16),
              ListTile(
                leading: const Icon(Icons.monitor_heart_outlined),
                title: const Text('Gesture diagnostics'),
                subtitle: const Text('Record how Android reacts to a gesture'),
                trailing: const Icon(Icons.chevron_right),
                onTap: () => Navigator.of(context).push(
                  MaterialPageRoute(
                    builder: (_) => const BudsDiagnosticsScreen(),
                  ),
                ),
              ),
            ],
          ),
        ),
      ],
    ),
  );
}

class RedmiBudsScreen extends StatefulWidget {
  const RedmiBudsScreen({super.key});

  @override
  State<RedmiBudsScreen> createState() => _RedmiBudsScreenState();
}

class _RedmiBudsScreenState extends State<RedmiBudsScreen> {
  static const _service = MethodChannel('remote_control/redmi_buds');
  Map<String, Object?>? _settings;
  bool _busy = false;
  String _side = 'left';
  String? _error;

  Future<void> _fetch({String? gesture, String? side, int? value}) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      if (await _service.invokeMethod<bool>('permission') != true) {
        if (mounted) {
          setState(() => _error = 'Nearby devices permission is required.');
        }
        return;
      }
      if (!mounted) return;
      final settings = await _service.invokeMapMethod<String, Object?>(
        gesture == null ? 'read' : 'setGesture',
        gesture == null
            ? null
            : {'gesture': gesture, 'side': side, 'value': value},
      );
      if (!mounted) return;
      setState(() => _settings = settings);
      if (side != null) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Setting confirmed on the buds')),
        );
      }
    } on PlatformException catch (error) {
      if (!mounted) return;
      setState(() {
        _settings = null;
        _error = error.message ?? 'Could not read the buds.';
      });
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  String _mapping(Object? value) => switch (value) {
    0 => 'Voice assistant',
    1 => 'Play / pause',
    2 => 'Previous track',
    3 => 'Next track',
    4 => 'Volume up',
    5 => 'Volume down',
    8 => 'None',
    _ => 'Unrecognized setting',
  };

  String _gestureLabel(String id) => switch (id) {
    'single' => 'Single tap',
    'double' => 'Double tap',
    'triple' => 'Triple tap',
    _ => 'Press and hold',
  };

  Future<void> _choose(Map gesture, String side) async {
    final id = gesture['id'] as String;
    final current = gesture[side];
    final value = await showDialog<int>(
      context: context,
      builder: (context) => SimpleDialog(
        title: Text('${_gestureLabel(id)} · $side'),
        children: [
          for (final value in (gesture['actions'] as List).whereType<int>())
            SimpleDialogOption(
              onPressed: () => Navigator.of(context).pop(value),
              child: ListTile(
                contentPadding: EdgeInsets.zero,
                leading: current == value ? const Icon(Icons.check) : null,
                title: Text(_mapping(value)),
              ),
            ),
        ],
      ),
    );
    if (value != null && value != current && mounted) {
      await _fetch(gesture: id, side: side, value: value);
    }
  }

  Widget _batteryCard(Map<String, Object?> settings) => Card.filled(
    child: Padding(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text('Battery', style: Theme.of(context).textTheme.titleMedium),
          const SizedBox(height: 12),
          LayoutBuilder(
            builder: (context, constraints) {
              final columns = MediaQuery.textScalerOf(context).scale(1) > 1.65
                  ? 1
                  : 3;
              return Wrap(
                spacing: 12,
                runSpacing: 12,
                children: [
                  for (final (part, icon) in [
                    ('Left', Icons.earbuds_outlined),
                    ('Right', Icons.earbuds_outlined),
                    ('Case', Icons.battery_5_bar_outlined),
                  ])
                    SizedBox(
                      width:
                          (constraints.maxWidth - 12 * (columns - 1)) / columns,
                      child: Column(
                        children: [
                          Icon(icon),
                          Text(part),
                          Text(
                            switch (settings['${part.toLowerCase()}Battery']) {
                              final int level => '$level%',
                              _ => 'Unavailable',
                            },
                            style: Theme.of(context).textTheme.titleSmall,
                          ),
                        ],
                      ),
                    ),
                ],
              );
            },
          ),
          if (settings['firmware'] case final String firmware) ...[
            const SizedBox(height: 12),
            Text(
              'Firmware $firmware',
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ],
        ],
      ),
    ),
  );

  Widget _gestures(Map<String, Object?> settings) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Text('Touch controls', style: Theme.of(context).textTheme.titleMedium),
      const SizedBox(height: 8),
      SegmentedButton<String>(
        segments: const [
          ButtonSegment(value: 'left', label: Text('Left earbud')),
          ButtonSegment(value: 'right', label: Text('Right earbud')),
        ],
        selected: {_side},
        onSelectionChanged: (selection) =>
            setState(() => _side = selection.single),
      ),
      const SizedBox(height: 8),
      Card.filled(
        child: Column(
          children: [
            for (final gesture
                in (settings['gestures'] as List).whereType<Map>())
              ListTile(
                title: Text(_gestureLabel(gesture['id'] as String)),
                subtitle: Text(_mapping(gesture[_side])),
                trailing: const Icon(Icons.chevron_right),
                enabled: !_busy,
                onTap: _busy ? null : () => _choose(gesture, _side),
              ),
          ],
        ),
      ),
    ],
  );

  @override
  Widget build(BuildContext context) {
    final settings = _settings;
    return Scaffold(
      appBar: AppBar(
        title: const Text('Redmi Buds 6 Active'),
        actions: [
          if (settings != null)
            IconButton(
              icon: const Icon(Icons.refresh),
              tooltip: 'Refresh from buds',
              onPressed: _busy ? null : () => _fetch(),
            ),
        ],
      ),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            if (_busy) const LinearProgressIndicator(),
            if (_error case final error?)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 12),
                child: Text(
                  error,
                  style: TextStyle(color: Theme.of(context).colorScheme.error),
                ),
              ),
            if (settings == null)
              Card.filled(
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Earbud settings',
                        style: Theme.of(context).textTheme.titleMedium,
                      ),
                      const SizedBox(height: 8),
                      const Text(
                        'Connect the buds to the phone, then read their battery levels and touch controls.',
                      ),
                      const SizedBox(height: 12),
                      FilledButton.icon(
                        onPressed: _busy ? null : () => _fetch(),
                        icon: const Icon(Icons.bluetooth_connected),
                        label: const Text('Read earbud settings'),
                      ),
                    ],
                  ),
                ),
              )
            else ...[
              _batteryCard(settings),
              const SizedBox(height: 20),
              _gestures(settings),
            ],
          ],
        ),
      ),
    );
  }
}
