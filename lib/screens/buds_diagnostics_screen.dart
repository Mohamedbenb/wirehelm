import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

class BudsDiagnosticsScreen extends StatefulWidget {
  const BudsDiagnosticsScreen({super.key});

  @override
  State<BudsDiagnosticsScreen> createState() => _BudsDiagnosticsState();
}

class _BudsDiagnosticsState extends State<BudsDiagnosticsScreen> {
  static const _channel = EventChannel('remote_control/buds_diagnostics');
  final _entries = <String>[];
  final _clock = Stopwatch();
  StreamSubscription<Object?>? _capture;
  String? _error;

  void _start() {
    setState(() {
      _entries.clear();
      _error = null;
      _clock
        ..reset()
        ..start();
      _capture = _channel.receiveBroadcastStream().listen(
        (value) {
          if (!mounted || value is! Map) return;
          _add(value['ms'] as int, '${value['label']}\n${value['state']}');
        },
        onError: (Object error) {
          if (!mounted) return;
          setState(() => _error = 'Android capture could not start.');
          unawaited(_stop());
        },
        onDone: () {
          if (!mounted) return;
          _clock.stop();
          setState(() => _capture = null);
        },
      );
    });
  }

  void _add(int ms, String description) {
    setState(() {
      _entries.insert(0, '${(ms / 1000).toStringAsFixed(1)} s  $description');
      if (_entries.length > 300) _entries.removeLast();
    });
  }

  Future<void> _stop() async {
    final capture = _capture;
    if (capture == null) return;
    _clock.stop();
    await capture.cancel();
    if (mounted) setState(() => _capture = null);
  }

  @override
  void dispose() {
    unawaited(_capture?.cancel());
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final recording = _capture != null;
    return Scaffold(
      appBar: AppBar(
        title: const Text('Earbud gesture diagnostics'),
        actions: [
          IconButton(
            tooltip: 'Copy results',
            icon: const Icon(Icons.copy),
            onPressed: _entries.isEmpty
                ? null
                : () => Clipboard.setData(
                    ClipboardData(text: _entries.reversed.join('\n\n')),
                  ),
          ),
        ],
      ),
      body: SafeArea(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.all(20),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text(
                    'Start a two-minute capture. Mark each attempt, then touch '
                    'the bud. Compare playback with the same track paused.',
                  ),
                  const SizedBox(height: 8),
                  const Text(
                    'Shows media volume, playback, route and external keys '
                    'delivered to this screen. Some Bluetooth commands are '
                    'handled by Android before Wirehelm can see them.',
                  ),
                  const SizedBox(height: 12),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      FilledButton(
                        onPressed: recording ? _stop : _start,
                        child: Text(
                          recording ? 'Stop capture' : 'Start capture',
                        ),
                      ),
                      for (final side in ['Left', 'Right'])
                        OutlinedButton(
                          onPressed: recording
                              ? () => _add(
                                  _clock.elapsedMilliseconds,
                                  '$side attempt',
                                )
                              : null,
                          child: Text('Mark ${side.toLowerCase()}'),
                        ),
                    ],
                  ),
                  if (_error case final error?) Text(error),
                ],
              ),
            ),
            Expanded(
              child: ListView.builder(
                padding: const EdgeInsets.symmetric(horizontal: 20),
                itemCount: _entries.length,
                itemBuilder: (_, index) => Padding(
                  padding: const EdgeInsets.only(bottom: 12),
                  child: Text(_entries[index]),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
