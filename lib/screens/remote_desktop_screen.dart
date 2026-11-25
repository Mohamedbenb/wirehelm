import 'dart:async';

import 'dart:ui' as ui;

import '../widgets/desktop_surface.dart';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/device.dart';
import '../services/plasma_power.dart';
import '../services/remote_desktop.dart';
import '../services/remote_keyboard.dart';
import '../ssh/ssh_session.dart';
import '../services/wayland_access.dart';
import '../widgets/wayland_access_button.dart';

class RemoteDesktopScreen extends StatefulWidget {
  final Device device;
  final SshSession session;
  final bool startOnOpen;

  const RemoteDesktopScreen({
    super.key,
    required this.device,
    required this.session,
    this.startOnOpen = false,
  });

  @override
  State<RemoteDesktopScreen> createState() => _RemoteDesktopScreenState();
}

class _RemoteDesktopScreenState extends State<RemoteDesktopScreen>
    with WidgetsBindingObserver {
  RemoteDesktopStream? _stream;
  StreamSubscription<Uint8List>? _frames;
  StreamSubscription<String>? _errors;
  final _displayed = ValueNotifier<ui.Image?>(null);
  ui.Image? get _frame => _displayed.value;
  Timer? _backgroundStop;
  late final Future<void> _preferencesReady;
  Uint8List? _pendingFrame;
  bool _decodingFrame = false;
  int _generation = 0;
  String? _error;
  bool _starting = false;
  bool _fullScreen = false;
  bool _requestingSleep = false;
  DesktopInputMode _inputMode = DesktopInputMode.pointer;
  DesktopPointerSensitivity _sensitivity = DesktopPointerSensitivity.high;
  DesktopStreamMode _streamMode = DesktopStreamMode.fullHd;
  DesktopFrameRate _rate = DesktopFrameRate.balanced;
  String get _preferenceKey => 'desktop_view_v1_${widget.device.id}';
  double _lastTouchX = 0.5, _lastTouchY = 0.5;
  bool get _live => _stream != null && !_starting && _error == null;

  void _releaseFrameAfterPaint(ui.Image? image) {
    if (image == null) return;
    WidgetsBinding.instance.addPostFrameCallback((_) => image.dispose());
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    // A preference-store failure must still allow a session with the defaults.
    _preferencesReady = _loadPreferences().catchError((Object _) {});
    if (widget.startOnOpen) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && ModalRoute.of(context)?.isCurrent == true) {
          unawaited(_start());
        }
      });
    }
  }

  Future<void> _loadPreferences() async {
    final prefs = await SharedPreferences.getInstance();
    final saved = prefs.getStringList(_preferenceKey);
    if (!mounted || saved == null || saved.length != 4) return;
    setState(() {
      _streamMode =
          DesktopStreamMode.values.asNameMap()[saved[0]] ?? _streamMode;
      _rate = DesktopFrameRate.values.asNameMap()[saved[1]] ?? _rate;
      _inputMode = DesktopInputMode.values.asNameMap()[saved[2]] ?? _inputMode;
      _sensitivity =
          DesktopPointerSensitivity.values.asNameMap()[saved[3]] ??
          _sensitivity;
    });
  }

  Future<void> _restoreScreenChrome() async {
    await SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    await SystemChrome.setPreferredOrientations(const <DeviceOrientation>[]);
  }

  Future<void> _setFullScreen(bool enabled) async {
    if (_fullScreen == enabled) return;
    if (enabled) {
      await SystemChrome.setPreferredOrientations(const [
        DeviceOrientation.landscapeLeft,
        DeviceOrientation.landscapeRight,
      ]);
      await SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
    } else {
      await _restoreScreenChrome();
    }
    if (mounted) setState(() => _fullScreen = enabled);
  }

  Future<void> _start() async {
    await _preferencesReady;
    if (!mounted || _starting || _live || _backgroundStop != null) return;
    _generation++;
    _pendingFrame = null;
    final previous = _frame;
    setState(() {
      _starting = true;
      _error = null;
      _displayed.value = null;
    });
    _releaseFrameAfterPaint(previous);
    final stream = RemoteDesktopStream(
      device: widget.device,
      session: widget.session,
      mode: _streamMode,
      rate: _rate,
    );
    _stream = stream;
    _frames = stream.frames.listen(
      _onFrame,
      onError: _onError,
      onDone: () {
        if (mounted && _stream == stream && !_starting) {
          setState(() => _error ??= 'Desktop stream ended.');
        }
      },
    );
    _errors = stream.errors.listen(_onError);
    try {
      await stream.start();
      if (mounted && _stream == stream) setState(() => _starting = false);
    } catch (error) {
      if (mounted && _stream == stream) {
        setState(() {
          _starting = false;
          _error = '$error';
        });
      }
      await _disposeStream(stream);
    }
  }

  void _onFrame(Uint8List image) {
    if (!mounted) return;
    _pendingFrame = image;
    if (!_decodingFrame) unawaited(_decodePendingFrame());
  }

  Future<void> _decodePendingFrame() async {
    _decodingFrame = true;
    while (mounted && _pendingFrame != null) {
      final bytes = _pendingFrame!;
      final generation = _generation;
      _pendingFrame = null;
      ui.Codec? codec;
      try {
        codec = await ui.instantiateImageCodec(bytes);
        final decoded = await codec.getNextFrame();

        if (!mounted || generation != _generation) {
          decoded.image.dispose();
          continue;
        }
        final previous = _frame;
        _displayed.value = decoded.image;
        if (previous == null || _starting) setState(() => _starting = false);
        _releaseFrameAfterPaint(previous);
      } catch (error) {
        if (mounted && generation == _generation) _onError(error);
      } finally {
        codec?.dispose();
      }
    }
    _decodingFrame = false;
  }

  void _onError(Object error) {
    if (!mounted) return;
    setState(() {
      _starting = false;
      _error = '$error';
    });
    final stream = _stream;
    if (stream != null) unawaited(_disposeStream(stream));
  }

  Future<void> _stop() async {
    final stream = _stream;
    if (stream == null) return;
    _generation++;
    _pendingFrame = null;
    final previous = _frame;
    setState(() {
      _starting = false;

      _displayed.value = null;
    });
    _releaseFrameAfterPaint(previous);
    await _disposeStream(stream);
  }

  Future<void> _sendText() async {
    final controller = TextEditingController();
    final wayland = _stream?.wayland == true;
    final text = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Type to desktop'),
        content: TextField(
          controller: controller,
          autofocus: true,
          minLines: 1,
          maxLines: 5,
          textCapitalization: TextCapitalization.sentences,
          decoration: InputDecoration(
            hintText: wayland
                ? 'Pastes through the PC clipboard'
                : 'Text is sent only when you tap Send',
            border: OutlineInputBorder(),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, controller.text),
            child: const Text('Send'),
          ),
        ],
      ),
    );
    controller.dispose();
    if (text == null || text.isEmpty || !mounted) return;
    try {
      final stream = _stream;
      if (stream != null) {
        await stream.sendText(text);
      } else {
        await sendRemoteKeyboard(
          widget.device,
          widget.session,
          windows: widget.device.shellStyle == 'windows',
          text: text,
        );
      }
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Text received by the remote device')),
        );
      }
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('$error')));
      }
    }
  }

  Future<void> _clickAtPointer(String button) async {
    if (!_live) return;
    final action = _inputMode == DesktopInputMode.pointer
        ? 'clickAtCursor'
        : 'click';
    try {
      await _stream?.sendPointer(
        x: _lastTouchX,
        y: _lastTouchY,
        action: action,
        button: button,
      );
    } catch (error) {
      _onError(error);
    }
  }

  Future<void> _disposeStream(RemoteDesktopStream stream) async {
    if (_stream == stream) {
      _stream = null;
      _generation++;
      _pendingFrame = null;
      final frames = _frames;
      final errors = _errors;
      _frames = null;
      _errors = null;
      // Begin transport shutdown immediately, including cancelling the session timer.
      await Future.wait<void>([
        stream.stop(),
        if (frames != null) frames.cancel(),
        if (errors != null) errors.cancel(),
      ]);
      return;
    }
    await stream.stop();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    switch (state) {
      case AppLifecycleState.resumed:
      case AppLifecycleState.inactive:
        _backgroundStop?.cancel();
        _backgroundStop = null;
      case AppLifecycleState.hidden:
      case AppLifecycleState.paused:
        _backgroundStop ??= Timer(const Duration(seconds: 4), _leaveDesktop);
      case AppLifecycleState.detached:
        _backgroundStop?.cancel();
        _leaveDesktop();
    }
  }

  void _leaveDesktop() {
    unawaited(_stop());
    if (_fullScreen) unawaited(_setFullScreen(false));
  }

  @override
  void dispose() {
    _generation++;
    _backgroundStop?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    if (_fullScreen) unawaited(_restoreScreenChrome());
    final stream = _stream;
    if (stream != null) unawaited(_disposeStream(stream));
    _frame?.dispose();
    _displayed.dispose();
    super.dispose();
  }

  Widget _desktopView(BuildContext context) =>
      ValueListenableBuilder<ui.Image?>(
        valueListenable: _displayed,
        builder: (context, image, _) {
          if (image == null || _error != null) {
            return ColoredBox(
              color: Colors.black,
              child: Center(
                child: Padding(
                  padding: const EdgeInsets.all(24),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        _error == null
                            ? Icons.desktop_windows_outlined
                            : Icons.desktop_access_disabled_outlined,
                        size: 48,
                        color: Colors.white70,
                      ),
                      const SizedBox(height: 16),
                      Text(
                        _starting
                            ? 'Connecting to the desktop…'
                            : _error == null
                            ? 'Live desktop is off'
                            : 'Could not start live view',
                        style: Theme.of(context).textTheme.titleMedium
                            ?.copyWith(color: Colors.white),
                        textAlign: TextAlign.center,
                      ),
                      if (_starting && widget.device.shellStyle == 'linux') ...[
                        const SizedBox(height: 12),
                        const Text(
                          'Approve on the PC if KDE asks.',
                          style: TextStyle(color: Colors.white70),
                        ),
                      ],
                      if (_error != null) ...[
                        const SizedBox(height: 12),
                        SelectableText(
                          _error!,
                          style: const TextStyle(color: Colors.white70),
                          textAlign: TextAlign.center,
                        ),
                      ],
                      if (!_starting && !_live) ...[
                        const SizedBox(height: 20),
                        FilledButton.icon(
                          onPressed: _start,
                          icon: const Icon(Icons.play_arrow),
                          label: Text(
                            _error == null ? 'Start live view' : 'Retry',
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
            );
          }
          return DesktopSurface(
            image: image,
            enabled: _live,
            mode: _inputMode,
            sensitivity: _sensitivity,
            onPointer: (x, y, action, button, delta, deltaX, deltaY) {
              if (!_live) return;
              if (action != 'relative' &&
                  action != 'clickAtCursor' &&
                  action != 'downAtCursor' &&
                  action != 'upAtCursor') {
                _lastTouchX = x;
                _lastTouchY = y;
              }
              unawaited(
                _stream
                    ?.sendPointer(
                      x: x,
                      y: y,
                      action: action,
                      button: button,
                      delta: delta,
                      deltaX: deltaX,
                      deltaY: deltaY,
                    )
                    .catchError(_onError),
              );
            },
          );
        },
      );

  Widget _fullScreenView(BuildContext context) => PopScope(
    canPop: !_fullScreen,
    onPopInvokedWithResult: (didPop, _) {
      if (!didPop && _fullScreen) unawaited(_setFullScreen(false));
    },
    child: Scaffold(
      backgroundColor: Colors.black,
      body: SafeArea(
        child: Row(
          children: [
            Expanded(child: _desktopView(context)),
            SizedBox(
              width: 48,
              child: Material(
                color: const Color(0xff202124),
                child: IconButtonTheme(
                  data: IconButtonThemeData(
                    style: IconButton.styleFrom(
                      foregroundColor: Colors.white,
                      disabledForegroundColor: Colors.white38,
                    ),
                  ),
                  child: ListView(
                    padding: EdgeInsets.zero,
                    children: [
                      IconButton(
                        tooltip: 'Exit full screen',
                        onPressed: () => _setFullScreen(false),
                        icon: const Icon(Icons.fullscreen_exit),
                      ),
                      _optionsMenuButton(),
                      if (_live) ...[
                        IconButton(
                          tooltip: 'Type text',
                          onPressed: _sendText,
                          icon: const Icon(Icons.keyboard_outlined),
                        ),
                        IconButton(
                          tooltip: 'Left click',
                          onPressed: () => _clickAtPointer('left'),
                          icon: const Icon(Icons.ads_click),
                        ),
                        IconButton(
                          tooltip: 'Right click',
                          onPressed: () => _clickAtPointer('right'),
                          icon: const Icon(Icons.mouse_outlined),
                        ),
                      ],
                      if (_live || _starting)
                        IconButton(
                          tooltip: 'Stop live desktop',
                          onPressed: _stop,
                          icon: const Icon(Icons.stop_circle_outlined),
                        ),
                    ],
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    ),
  );

  Future<void> _showOptionsDialog() async {
    await _preferencesReady;
    if (!mounted) return;
    var mode = _streamMode;
    var rate = _rate;
    var input = _inputMode;
    var sensitivity = _sensitivity;
    final accepted = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (context, update) {
          final image = _frame;
          return AlertDialog(
            title: const Text('Live desktop options'),
            scrollable: true,
            content: SizedBox(
              width: 360,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                spacing: 14,
                children: [
                  if (image != null)
                    Text('Receiving ${image.width} × ${image.height}'),
                  DropdownButtonFormField<DesktopStreamMode>(
                    decoration: const InputDecoration(
                      labelText: 'Maximum capture width',
                    ),
                    initialValue: mode,
                    items: [
                      for (final option in DesktopStreamMode.values)
                        DropdownMenuItem(
                          value: option,
                          child: Text('${option.width} px'),
                        ),
                    ],
                    onChanged: (value) => update(() => mode = value ?? mode),
                  ),
                  DropdownButtonFormField<DesktopFrameRate>(
                    decoration: const InputDecoration(
                      labelText: 'Frame rate limit',
                    ),
                    initialValue: rate,
                    items: [
                      for (final option in DesktopFrameRate.values)
                        DropdownMenuItem(
                          value: option,
                          child: Text('${option.fps} fps'),
                        ),
                    ],
                    onChanged: (value) => update(() => rate = value ?? rate),
                  ),
                  DropdownButtonFormField<DesktopInputMode>(
                    decoration: const InputDecoration(
                      labelText: 'Pointer control',
                    ),
                    initialValue: input,
                    items: const [
                      DropdownMenuItem(
                        value: DesktopInputMode.pointer,
                        child: Text('Trackpad'),
                      ),
                      DropdownMenuItem(
                        value: DesktopInputMode.touch,
                        child: Text('Direct touch'),
                      ),
                    ],
                    onChanged: (value) => update(() => input = value ?? input),
                  ),
                  if (input == DesktopInputMode.pointer)
                    DropdownButtonFormField<DesktopPointerSensitivity>(
                      decoration: const InputDecoration(
                        labelText: 'Trackpad sensitivity',
                      ),
                      initialValue: sensitivity,
                      items: [
                        for (final option in DesktopPointerSensitivity.values)
                          DropdownMenuItem(
                            value: option,
                            child: Text(option.label),
                          ),
                      ],
                      onChanged: (value) =>
                          update(() => sensitivity = value ?? sensitivity),
                    ),
                ],
              ),
            ),
            actions: [
              if (widget.device.commandProfile == 'cachyos' && _live)
                TextButton(
                  onPressed: _requestingSleep
                      ? null
                      : () {
                          Navigator.pop(dialogContext);
                          unawaited(_lockAndSleep());
                        },
                  child: const Text('Lock & sleep'),
                ),
              TextButton(
                onPressed: () => Navigator.pop(dialogContext),
                child: const Text('Cancel'),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(dialogContext, true),
                child: const Text('Save'),
              ),
            ],
          );
        },
      ),
    );
    if (!mounted || accepted != true) return;
    final restart = _stream != null && (mode != _streamMode || rate != _rate);
    setState(() {
      _streamMode = mode;
      _rate = rate;
      _inputMode = input;
      _sensitivity = sensitivity;
    });
    final save = _savePreferences().catchError((Object _) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text(
              'Options applied for this session. Could not save them on the phone.',
            ),
          ),
        );
      }
    });
    if (restart) {
      await _stop();
      if (mounted) await _start();
    }
    await save;
  }

  Future<void> _savePreferences() async {
    final key = _preferenceKey;
    final values = [
      _streamMode.name,
      _rate.name,
      _inputMode.name,
      _sensitivity.name,
    ];
    final prefs = await SharedPreferences.getInstance();
    if (!await prefs.setStringList(key, values)) {
      throw StateError('Could not save desktop options.');
    }
  }

  Future<void> _lockAndSleep() async {
    if (_requestingSleep || !_live) return;
    setState(() => _requestingSleep = true);
    try {
      final accepted = await requestPlasmaPower(
        context,
        device: widget.device,
        session: widget.session,
        action: PlasmaPowerAction.lockAndSleep,
      );
      if (mounted && accepted) await _stop();
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(error is StateError ? error.message : '$error'),
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _requestingSleep = false);
    }
  }

  Widget _optionsMenuButton() => IconButton(
    tooltip: 'Live desktop options',
    onPressed: _starting ? null : _showOptionsDialog,
    icon: const Icon(Icons.tune),
  );

  @override
  Widget build(BuildContext context) {
    if (_fullScreen) return _fullScreenView(context);
    return Scaffold(
      appBar: AppBar(
        title: const Text('Live desktop'),
        actions: [
          if (_stream == null && widget.device.shellStyle == 'linux')
            WaylandAccessButton(
              device: widget.device,
              session: widget.session,
              mode: WaylandAccessMode.desktop,
              enabled: !_starting,
            ),
          if (_frame != null)
            IconButton(
              tooltip: 'Type text',
              onPressed: _live ? _sendText : null,
              icon: const Icon(Icons.keyboard_outlined),
            ),
          if (_frame != null)
            IconButton(
              tooltip: 'Full screen · landscape',
              onPressed: () => _setFullScreen(true),
              icon: const Icon(Icons.fullscreen),
            ),
          _optionsMenuButton(),
          if (_starting || _live)
            IconButton(
              tooltip: 'Stop live desktop',
              onPressed: _stop,
              icon: const Icon(Icons.stop_circle_outlined),
            ),
        ],
      ),
      body: SafeArea(
        child: Column(
          children: [
            if (_starting) const LinearProgressIndicator(),
            Expanded(child: _desktopView(context)),
            if (_live)
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 12),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.end,
                  children: [
                    TextButton.icon(
                      onPressed: () => _clickAtPointer('left'),
                      icon: const Icon(Icons.ads_click),
                      label: const Text('Left click'),
                    ),
                    TextButton.icon(
                      onPressed: () => _clickAtPointer('right'),
                      icon: const Icon(Icons.mouse_outlined),
                      label: const Text('Right click'),
                    ),
                  ],
                ),
              ),
            if (_frame != null)
              Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 8,
                ),
                child: Row(
                  children: [
                    Icon(
                      Icons.circle,
                      size: 12,
                      color: _error == null ? Colors.green : Colors.red,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        _error != null
                            ? 'Live view stopped. Tap Details for the error.'
                            : _inputMode == DesktopInputMode.pointer
                            ? 'Trackpad: swipe to move · tap to click in place · double-tap and hold to drag · ${_sensitivity.label}'
                            : 'Direct touch: tap to click, drag to move items · right-click button',
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: Theme.of(context).textTheme.bodySmall,
                      ),
                    ),
                    if (_error != null)
                      TextButton(
                        onPressed: () => showDialog<void>(
                          context: context,
                          builder: (context) => AlertDialog(
                            title: const Text('Live desktop error'),
                            content: SingleChildScrollView(
                              child: SelectableText(_error!),
                            ),
                            actions: [
                              TextButton(
                                onPressed: () => Navigator.pop(context),
                                child: const Text('Close'),
                              ),
                            ],
                          ),
                        ),
                        child: const Text('Details'),
                      ),
                    if (_error != null)
                      TextButton(onPressed: _start, child: const Text('Retry')),
                  ],
                ),
              ),
            if (_frame == null && !_starting && _error == null)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
                child: Text(
                  'Live desktop uses the device’s SSH connection. It stops when you leave this page, keep Wirehelm in the background, or reach the 10-minute session limit.',
                  textAlign: TextAlign.center,
                  style: Theme.of(context).textTheme.bodySmall,
                ),
              ),
          ],
        ),
      ),
    );
  }
}
