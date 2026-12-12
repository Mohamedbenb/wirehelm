import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../models/device.dart';
import '../services/remote_clipboard.dart';
import '../ssh/ssh_session.dart';

typedef _Entry = ({String id, String preview, String kind});

class PcClipboardScreen extends StatefulWidget {
  const PcClipboardScreen({
    super.key,
    required this.device,
    required this.session,
  });

  final Device device;
  final SshSession session;

  @override
  State<PcClipboardScreen> createState() => _PcClipboardScreenState();
}

class _PcClipboardScreenState extends State<PcClipboardScreen> {
  late final AppLifecycleListener _lifecycle;
  Timer? _timer;
  List<_Entry>? _entries;
  String? _status, _selected, _fullText;
  String _query = '';
  int _generation = 0;
  bool _refreshing = false;
  bool _opening = false;

  bool get _foreground =>
      WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;

  @override
  void initState() {
    super.initState();
    _lifecycle = AppLifecycleListener(
      onStateChange: (state) {
        if (state == AppLifecycleState.resumed) {
          _refresh();
        } else {
          _timer?.cancel();
          _generation++;
          setState(() {
            _entries = null;
            _status = _selected = _fullText = null;
            _query = '';
            _opening = false;
          });
        }
      },
    );
    _refresh();
  }

  Future<void> _refresh() async {
    if (!_foreground || _refreshing) return;
    _timer?.cancel();
    _refreshing = true;
    final generation = _generation;
    List<_Entry>? entries;
    String? status;
    try {
      final reply = await readPcClipboardHistory(widget.device, widget.session);
      status = reply['status'] as String?;
      if (reply['entries'] case final List values) {
        entries = [
          for (final value in values)
            (
              id: value['id'] as String,
              preview: value['preview'] as String,
              kind: value['kind'] as String,
            ),
        ];
      }
    } catch (_) {
      status = 'unavailable';
    }
    _refreshing = false;
    if (!mounted || !_foreground) return;
    if (generation != _generation) {
      _refresh();
      return;
    }
    setState(() {
      _entries = entries;
      _status = status;
      if (entries?.any((entry) => entry.id == _selected) != true) {
        _selected = _fullText = null;
      }
    });
    _timer = Timer(Duration(seconds: status == null ? 5 : 12), _refresh);
  }

  Future<void> _readEntry(_Entry entry, {required bool copy}) async {
    if (_opening || !_foreground) return;
    final generation = _generation;
    setState(() => _opening = true);
    try {
      final reply = await readPcClipboardHistory(
        widget.device,
        widget.session,
        entryId: entry.id,
      );
      if (!mounted || !_foreground || generation != _generation) return;
      if (reply['text'] case final String text) {
        if (copy) {
          await Clipboard.setData(ClipboardData(text: text));
          if (mounted && _foreground) _notice('Copied to phone');
        } else {
          setState(() {
            _selected = entry.id;
            _fullText = text;
          });
        }
      } else {
        _notice(switch (reply['status']) {
          'changed' => 'This item is no longer in the PC clipboard history.',
          'too_large' => 'This clipboard item exceeds 64 KiB.',
          'locked' => 'Unlock the PC to read its clipboard history.',
          _ => 'Could not read this clipboard item.',
        });
      }
    } catch (_) {
      if (mounted && _foreground && generation == _generation) {
        _notice('Could not read this clipboard item.');
      }
    } finally {
      if (mounted && generation == _generation) {
        setState(() => _opening = false);
      }
    }
  }

  void _notice(String message) =>
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(message)));

  @override
  void dispose() {
    _timer?.cancel();
    _lifecycle.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final entries = _entries;
    final filtered = entries
        ?.where((entry) => entry.preview.toLowerCase().contains(_query))
        .toList();
    return Scaffold(
      appBar: AppBar(
        title: const Text('PC clipboard'),
        actions: [
          IconButton(
            tooltip: 'Refresh clipboard history',
            onPressed: _refresh,
            icon: const Icon(Icons.refresh),
          ),
        ],
      ),
      body: SafeArea(
        child: Column(
          children: [
            if (entries?.isNotEmpty == true)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
                child: TextField(
                  onChanged: (text) =>
                      setState(() => _query = text.trim().toLowerCase()),
                  decoration: const InputDecoration(
                    labelText: 'Search clipboard previews',
                    prefixIcon: Icon(Icons.search),
                  ),
                ),
              ),
            Expanded(
              child: switch (filtered) {
                null when _status == null => const Center(
                  child: CircularProgressIndicator(),
                ),
                null => Center(
                  child: Text(switch (_status) {
                    'locked' => 'Unlock the PC to read its clipboard history.',
                    'disconnected' =>
                      'Reconnect to the PC to view clipboard history.',
                    _ => 'KDE clipboard history is unavailable on this PC.',
                  }, textAlign: TextAlign.center),
                ),
                [] => Center(
                  child: Text(
                    entries!.isEmpty
                        ? 'The PC clipboard history is empty.'
                        : 'No matching clipboard items.',
                  ),
                ),
                final items => ListView.builder(
                  padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
                  itemCount: items.length,
                  itemBuilder: (context, index) {
                    final item = items[index];
                    final expanded = item.id == _selected;
                    final text = item.kind == 'text';
                    return Card(
                      child: ListTile(
                        leading: Icon(
                          item.kind == 'image'
                              ? Icons.image_outlined
                              : Icons.content_paste_outlined,
                        ),
                        title: expanded && _fullText != null
                            ? SelectableText(_fullText!)
                            : Text(
                                item.preview.isEmpty
                                    ? 'Clipboard item'
                                    : item.preview,
                                maxLines: 4,
                                overflow: TextOverflow.ellipsis,
                              ),
                        onTap: !text || _opening
                            ? null
                            : () {
                                if (expanded) {
                                  setState(() => _selected = _fullText = null);
                                } else {
                                  _readEntry(item, copy: false);
                                }
                              },
                        trailing: text
                            ? IconButton(
                                tooltip: 'Copy to phone',
                                onPressed: _opening
                                    ? null
                                    : () => _readEntry(item, copy: true),
                                icon: const Icon(Icons.copy),
                              )
                            : null,
                      ),
                    );
                  },
                ),
              },
            ),
          ],
        ),
      ),
    );
  }
}
