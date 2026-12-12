import 'dart:async';

import 'package:flutter/material.dart';

import '../services/plasma_settings.dart';
import '../widgets/edge_panel_control_toggle.dart';
import 'plasma_text_size_screen.dart';

class PlasmaDisplayScreen extends StatefulWidget {
  const PlasmaDisplayScreen({super.key, required this.settings});
  final PlasmaSettings settings;

  @override
  State<PlasmaDisplayScreen> createState() => _PlasmaDisplayScreenState();
}

class _PlasmaDisplayScreenState extends State<PlasmaDisplayScreen> {
  static const _rotations = {
    1: 'Landscape',
    2: 'Left',
    4: 'Upside down',
    8: 'Right',
    16: 'Mirrored',
    32: 'Mirrored left',
    64: 'Mirrored upside down',
    128: 'Mirrored right',
  };
  static const _layouts = {
    'extend': 'Extend',
    'mirror': 'Mirror',
    'single': 'Use one display',
  };
  static const _sides = {
    'left': 'Left',
    'right': 'Right',
    'above': 'Above',
    'below': 'Below',
  };
  static const _presetLabels = {
    'gaming': 'Gaming',
    'work': 'Work',
    'watching': 'Watching',
  };

  final _x = TextEditingController();
  final _y = TextEditingController();
  List<PlasmaDisplay> _outputs = [];
  Set<String> _savedPresets = {};
  PlasmaDisplay? _selected;
  bool _enabled = false, _primary = false, _busy = false;
  int _rotation = 1;
  double _scale = 1;
  String? _mode, _mirror, _error, _message, _restoreToken;
  String _layout = 'extend', _side = 'right';
  String? _mainDisplay, _otherDisplay;
  Timer? _restoreExpiry;

  @override
  void initState() {
    super.initState();
    _refresh();
  }

  @override
  void dispose() {
    _restoreExpiry?.cancel();
    _x.dispose();
    _y.dispose();
    super.dispose();
  }

  void _choose(PlasmaDisplay display) {
    _selected = display;
    _enabled = display.enabled;
    _primary = display.primary;
    _rotation = display.rotation;
    _scale = display.scale;
    _mode = display.currentMode;
    if (!display.modes.any((mode) => mode.id == _mode)) {
      _mode = display.modes.firstOrNull?.id;
    }
    _mirror = _outputs
        .where((item) => item.id == display.mirrorId)
        .firstOrNull
        ?.name;
    _x.text = display.x.toString();
    _y.text = display.y.toString();
  }

  void _readOutputs(Map<String, dynamic> result) {
    final selectedName = _selected?.name;
    _outputs = PlasmaDisplay.fromResponse(result);
    _savedPresets = (result['savedPresets'] as List? ?? const [])
        .whereType<String>()
        .toSet();
    final display =
        _outputs.where((item) => item.name == selectedName).firstOrNull ??
        _outputs.where((item) => item.primary).firstOrNull ??
        _outputs.first;
    _choose(display);
    if (!_outputs.any((output) => output.name == _mainDisplay)) {
      _mainDisplay =
          (_outputs.where((output) => output.primary).firstOrNull ?? display)
              .name;
    }
    _chooseLayoutDisplays(_mainDisplay!);
    _restoreExpiry?.cancel();
    final remaining = result['restoreMs'] as int? ?? 0;
    _restoreToken = remaining > 0 ? result['restoreToken'] as String? : null;
    if (_restoreToken != null) {
      _restoreExpiry = Timer(Duration(milliseconds: remaining), () {
        if (mounted) setState(() => _restoreToken = null);
      });
    }
  }

  Future<void> _refresh() async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
      _message = null;
    });
    try {
      final result = await widget.settings.run({'action': 'displays'});
      if (mounted) setState(() => _readOutputs(result));
    } catch (error) {
      if (mounted) setState(() => _error = _errorMessage(error));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  String _errorMessage(Object error) =>
      error is StateError ? error.message : '$error';

  void _chooseLayoutDisplays(String primary) {
    _mainDisplay = primary;
    if (!_outputs.any(
      (output) => output.name != primary && output.name == _otherDisplay,
    )) {
      final main = _outputs.firstWhere((output) => output.name == primary);
      final other =
          _outputs
              .where((output) => output.name != primary && output.enabled)
              .firstOrNull ??
          _outputs.where((output) => output.name != primary).firstOrNull;
      _otherDisplay = other?.name;
      _side = switch (other) {
        final other? when other.x < main.x => 'left',
        final other? when other.x > main.x => 'right',
        final other? when other.y < main.y => 'above',
        final other? when other.y > main.y => 'below',
        _ => 'right',
      };
    }
  }

  Future<void> _applyLayout() async {
    final primary = _outputs.firstWhere((item) => item.name == _mainDisplay);
    final target = _outputs
        .where((item) => item.name == _otherDisplay)
        .firstOrNull;
    await _change({
      'action': 'layout',
      'layout': _layout,
      'primary': {'name': primary.name, 'id': primary.id},
      if (_layout != 'single' && target != null)
        'target': {'name': target.name, 'id': target.id},
      if (_layout == 'extend') 'side': _side,
    }, 'Display layout applied.');
  }

  Future<void> _apply({String? savePreset}) async {
    final output = _selected;
    if (output == null || _busy) return;
    final x = int.tryParse(_x.text.trim());
    final y = int.tryParse(_y.text.trim());
    if (x == null || y == null) {
      setState(
        () => _error = 'Enter a whole number for each display position.',
      );
      return;
    }
    await _change(
      {
        'action': 'apply',
        'id': output.id,
        'name': output.name,
        'enabled': _enabled,
        'primary': _primary,
        'mode': _mode,
        'scale': _scale,
        'rotation': _rotation,
        'x': x,
        'y': y,
        'mirror': _mirror,
        'savePreset': ?savePreset,
      },
      savePreset == null
          ? 'Display changes applied.'
          : 'Display changes applied and saved to ${_presetLabels[savePreset]}.',
    );
  }

  Future<void> _applyAndSave() async {
    final preset = await showDialog<String>(
      context: context,
      builder: (context) => SimpleDialog(
        title: const Text('Apply and save to preset'),
        children: [
          for (final entry in _presetLabels.entries)
            SimpleDialogOption(
              onPressed: () => Navigator.pop(context, entry.key),
              child: Text(entry.value),
            ),
        ],
      ),
    );
    if (mounted && preset != null) await _apply(savePreset: preset);
  }

  Future<void> _restore() async {
    final token = _restoreToken;
    if (_busy || token == null) return;
    await _change({
      'action': 'restore',
      'token': token,
    }, 'Previous display settings restored.');
  }

  Future<void> _applyPreset(String id, String label) => _change(
    {'action': 'preset', 'preset': id},
    id == 'original'
        ? 'Original display and text settings restored.'
        : '$label preset applied.',
  );

  Widget _presets() => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Text('Presets', style: Theme.of(context).textTheme.titleMedium),
      Card(
        child: Column(
          children: [
            for (final (id, label, detail, icon) in const [
              (
                'gaming',
                'Gaming',
                '180 Hz main display · Taskbars on both displays',
                Icons.sports_esports_outlined,
              ),
              (
                'work',
                'Work',
                '180 Hz main display · Taskbars on both displays',
                Icons.work_outline,
              ),
              (
                'watching',
                'Watching',
                'HDMI only · Larger text and interface',
                Icons.tv,
              ),
            ])
              ListTile(
                leading: Icon(icon),
                title: Text(label),
                subtitle: Text(
                  _savedPresets.contains(id) ? 'Saved settings' : detail,
                ),
                trailing: PopupMenuButton<String>(
                  enabled: !_busy,
                  tooltip: '$label preset options',
                  onSelected: (action) => _change(
                    {'action': action, 'preset': id},
                    action == 'save_preset'
                        ? 'Current display and text settings saved to $label.'
                        : '$label will use its default settings next time.',
                  ),
                  itemBuilder: (context) => [
                    const PopupMenuItem(
                      value: 'save_preset',
                      child: Text('Save current settings'),
                    ),
                    if (_savedPresets.contains(id))
                      const PopupMenuItem(
                        value: 'reset_preset',
                        child: Text('Reset to default'),
                      ),
                  ],
                ),
                onTap: _busy ? null : () => _applyPreset(id, label),
              ),
          ],
        ),
      ),
      EdgePanelControlToggle(
        control: EdgePanelControl.displayPresets,
        deviceId: widget.settings.device.id,
      ),
      TextButton(
        onPressed: _busy ? null : () => _applyPreset('original', 'Original'),
        child: const Text('Restore original display and text settings'),
      ),
      const SizedBox(height: 12),
    ],
  );

  Future<void> _change(Map<String, Object?> request, String message) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
      _message = null;
    });
    try {
      final result = await widget.settings.run(request);
      if (!mounted) return;
      setState(() {
        _readOutputs(result);
        _message = message;
      });
    } catch (error) {
      if (mounted) setState(() => _error = _errorMessage(error));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Widget _select<T>({
    required String label,
    required T value,
    required List<DropdownMenuItem<T>> items,
    required ValueChanged<T?>? change,
  }) => Padding(
    padding: const EdgeInsets.only(bottom: 12),
    child: InputDecorator(
      decoration: InputDecoration(
        labelText: label,
        border: const OutlineInputBorder(),
      ),
      child: DropdownButtonHideUnderline(
        child: DropdownButton<T>(
          isDense: true,
          isExpanded: true,
          value: value,
          items: items,
          onChanged: change,
        ),
      ),
    ),
  );

  DropdownMenuItem<String> _outputItem(PlasmaDisplay output) =>
      DropdownMenuItem(
        value: output.name,
        child: Text(
          '${output.name}${output.primary && output.enabled
              ? ' · Primary'
              : !output.enabled
              ? ' · Disabled'
              : ''}',
          overflow: TextOverflow.ellipsis,
        ),
      );

  Widget _quickLayout() => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      _select<String>(
        label: 'Layout',
        value: _layout,
        items: [
          for (final layout in _layouts.entries)
            DropdownMenuItem(value: layout.key, child: Text(layout.value)),
        ],
        change: _busy ? null : (value) => setState(() => _layout = value!),
      ),
      _select<String>(
        label: _layout == 'single' ? 'Display to use' : 'Main display',
        value: _mainDisplay!,
        items: _outputs.map(_outputItem).toList(),
        change: _busy
            ? null
            : (value) => setState(() => _chooseLayoutDisplays(value!)),
      ),
      if (_layout != 'single')
        _select<String>(
          label: _layout == 'mirror' ? 'Display to mirror onto' : 'Extend to',
          value: _otherDisplay!,
          items: [
            for (final output in _outputs)
              if (output.name != _mainDisplay) _outputItem(output),
          ],
          change: _busy
              ? null
              : (value) => setState(() => _otherDisplay = value),
        ),
      if (_layout == 'extend')
        _select<String>(
          label: 'Position relative to main display',
          value: _side,
          items: [
            for (final side in _sides.entries)
              DropdownMenuItem(value: side.key, child: Text(side.value)),
          ],
          change: _busy ? null : (value) => setState(() => _side = value!),
        ),
      FilledButton.icon(
        onPressed: _busy ? null : _applyLayout,
        icon: const Icon(Icons.monitor),
        label: const Text('Apply layout'),
      ),
      const SizedBox(height: 12),
    ],
  );

  @override
  Widget build(BuildContext context) {
    final selected = _selected;
    final canDisable = _outputs.any(
      (item) => item.name != selected?.name && item.enabled,
    );
    final scales = <double>{
      for (var percent = 50; percent <= 400; percent += 5) percent / 100,
      _scale,
    }.toList()..sort();
    return Scaffold(
      appBar: AppBar(
        title: const Text('Display configuration'),
        actions: [
          IconButton(
            tooltip: 'Refresh displays',
            onPressed: _busy ? null : _refresh,
            icon: const Icon(Icons.refresh),
          ),
        ],
      ),
      bottomNavigationBar: _restoreToken == null
          ? null
          : SafeArea(
              minimum: const EdgeInsets.fromLTRB(20, 8, 20, 8),
              child: OutlinedButton.icon(
                onPressed: _busy ? null : _restore,
                icon: const Icon(Icons.undo),
                label: const Text('Restore previous settings'),
              ),
            ),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.all(20),
          children: [
            if (_busy) const LinearProgressIndicator(),
            if (_outputs.isNotEmpty) _presets(),
            Card(
              child: ListTile(
                leading: const Icon(Icons.text_fields),
                title: const Text('Plasma text size'),
                trailing: const Icon(Icons.chevron_right),
                onTap: _busy
                    ? null
                    : () => Navigator.of(context).push(
                        MaterialPageRoute<void>(
                          builder: (_) =>
                              PlasmaTextSizeScreen(settings: widget.settings),
                        ),
                      ),
              ),
            ),
            const SizedBox(height: 12),
            if (_outputs.length > 1) _quickLayout(),
            if (selected != null)
              ExpansionTile(
                key: ValueKey(_outputs.length > 1),
                initiallyExpanded: _outputs.length == 1,
                tilePadding: EdgeInsets.zero,
                expandedCrossAxisAlignment: CrossAxisAlignment.stretch,
                title: const Text('Advanced display settings'),
                children: [
                  _select<String>(
                    label: 'Display',
                    value: selected.name,
                    items: _outputs.map(_outputItem).toList(),
                    change: _busy
                        ? null
                        : (name) => setState(() {
                            _choose(
                              _outputs.firstWhere((item) => item.name == name),
                            );
                            _error = _message = null;
                          }),
                  ),
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('Enable display'),
                    value: _enabled,
                    onChanged: _busy || (_enabled && !canDisable)
                        ? null
                        : (enabled) => setState(() => _enabled = enabled),
                  ),
                  if (_enabled) ...[
                    SwitchListTile(
                      contentPadding: EdgeInsets.zero,
                      title: const Text('Primary display'),
                      value: _primary,
                      onChanged: _busy || selected.primary && selected.enabled
                          ? null
                          : (primary) => setState(() => _primary = primary),
                    ),
                    if (_mode != null)
                      _select<String>(
                        label: 'Resolution and refresh rate',
                        value: _mode!,
                        items: [
                          for (final mode in selected.modes)
                            DropdownMenuItem(
                              value: mode.id,
                              child: Text(mode.label),
                            ),
                        ],
                        change: _busy
                            ? null
                            : (mode) => setState(() => _mode = mode),
                      ),
                    _select<double>(
                      label: 'Scale',
                      value: _scale,
                      items: [
                        for (final scale in scales)
                          DropdownMenuItem(
                            value: scale,
                            child: Text('${(scale * 100).round()}%'),
                          ),
                      ],
                      change: _busy
                          ? null
                          : (scale) => setState(() => _scale = scale!),
                    ),
                    _select<int>(
                      label: 'Orientation',
                      value: _rotation,
                      items: [
                        for (final rotation in _rotations.entries)
                          DropdownMenuItem(
                            value: rotation.key,
                            child: Text(rotation.value),
                          ),
                      ],
                      change: _busy
                          ? null
                          : (rotation) => setState(() => _rotation = rotation!),
                    ),
                    if (_outputs.length > 1) ...[
                      _select<String>(
                        label: 'Mirror display',
                        value: _mirror ?? '',
                        items: [
                          const DropdownMenuItem(
                            value: '',
                            child: Text('Independent'),
                          ),
                          for (final output in _outputs)
                            if (output.name != selected.name &&
                                (output.enabled || output.name == _mirror))
                              DropdownMenuItem(
                                value: output.name,
                                child: Text(output.name),
                              ),
                        ],
                        change: _busy
                            ? null
                            : (name) => setState(
                                () => _mirror = name == '' ? null : name,
                              ),
                      ),
                      if (_mirror == null)
                        Row(
                          children: [
                            Expanded(child: _position(_x, 'Horizontal (X)')),
                            const SizedBox(width: 12),
                            Expanded(child: _position(_y, 'Vertical (Y)')),
                          ],
                        ),
                    ],
                  ],
                  const SizedBox(height: 16),
                  FilledButton.icon(
                    onPressed: _busy || (_enabled && _mode == null)
                        ? null
                        : _apply,
                    icon: const Icon(Icons.monitor),
                    label: const Text('Apply display changes'),
                  ),
                  OutlinedButton.icon(
                    onPressed: _busy || (_enabled && _mode == null)
                        ? null
                        : _applyAndSave,
                    icon: const Icon(Icons.save_outlined),
                    label: const Text('Apply and save to preset'),
                  ),
                ],
              ),
            if (_message != null)
              Padding(
                padding: const EdgeInsets.only(top: 12),
                child: Text(_message!),
              ),
            if (_error != null)
              Padding(
                padding: const EdgeInsets.only(top: 12),
                child: Text(
                  _error!,
                  style: TextStyle(color: Theme.of(context).colorScheme.error),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _position(TextEditingController controller, String label) => TextField(
    controller: controller,
    enabled: !_busy,
    keyboardType: const TextInputType.numberWithOptions(signed: true),
    decoration: InputDecoration(
      labelText: label,
      border: const OutlineInputBorder(),
    ),
  );
}
