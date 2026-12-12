import '../services/model_jobs.dart';
import 'model_jobs_screen.dart';

import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';

import 'package:flutter/services.dart';
import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';
import 'package:markdown/markdown.dart' as md;
import 'package:shared_preferences/shared_preferences.dart';

import '../models/device.dart';
import '../services/local_model_chat.dart';
import '../services/open_code.dart';
import '../services/upload_store.dart';
import 'terminal_screen.dart';
import '../ssh/ssh_session.dart';

class LocalModelScreen extends StatefulWidget {
  const LocalModelScreen({
    super.key,
    this.device,
    this.excerpt,
    this.fromTerminal = false,
    required this.deviceId,
    required this.deviceName,
    required this.session,
  });

  final Device? device;
  final String? excerpt;
  final bool fromTerminal;
  final String deviceId;

  static Future<String?> open(
    BuildContext context,
    Device device,
    SshSession session,
    String excerpt, {
    bool fromTerminal = false,
  }) => Navigator.of(context).push<String>(
    MaterialPageRoute(
      builder: (_) => LocalModelScreen(
        deviceId: device.id,
        deviceName: device.name,
        device: device,
        session: session,
        excerpt: excerpt,
        fromTerminal: fromTerminal,
      ),
    ),
  );
  final String deviceName;
  final SshSession session;

  @override
  State<LocalModelScreen> createState() => _LocalModelScreenState();
}

class _LocalModelScreenState extends State<LocalModelScreen> {
  final _draft = TextEditingController();
  final _scroll = ScrollController();
  late final chat = LocalModelChat.forDevice(widget.deviceId);
  late Future<ModelInventory> inventory;
  bool _followScheduled = false;
  bool ready = false;
  bool agentMode = false;
  bool changingMemory = false;
  bool _insertingFile = false;
  late final jobs = ModelJobs(widget.session, widget.deviceId);
  Future<void> changeMemory(String op) async {
    if (changingMemory) return;
    setState(() => changingMemory = true);
    try {
      final result = await jobs.call({
        'op': op,
        'model': chat.model,
        'ctx': chat.budget,
        'keep': chat.keep == '0' ? '5m' : chat.keep,
      });
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(result['status'])));
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('$e')));
      }
    } finally {
      if (mounted) {
        setState(() {
          changingMemory = false;
          inventory = ModelInventory.read(widget.session, widget.deviceId);
          inventory.ignore();
        });
      }
    }
  }

  bool get _connected =>
      widget.session.isConnected && widget.session.deviceId == widget.deviceId;
  @override
  void initState() {
    super.initState();
    inventory = ModelInventory.read(widget.session, widget.deviceId);
    inventory.ignore();
    chat.addListener(_changed);
    if (widget.excerpt case final String excerpt) {
      chat.draft = [
        if (chat.draft.isNotEmpty) chat.draft,
        excerpt,
      ].join('\n\n');
    }
    _draft.text = chat.draft;
    chat.initialized.then((_) {
      if (mounted) setState(() => ready = true);
    });
  }

  void _changed() {
    if (_draft.text != chat.draft) {
      _draft.value = TextEditingValue(
        text: chat.draft,
        selection: TextSelection.collapsed(offset: chat.draft.length),
      );
    }
    _followReply();
    setState(() {});
  }

  @override
  void dispose() {
    chat.removeListener(_changed);
    _draft.dispose();
    _scroll.dispose();
    super.dispose();
  }

  Future<void> _insertTextFile() async {
    if (_insertingFile || chat.busy) return;
    setState(() => _insertingFile = true);
    String? error;
    try {
      final file = await UploadStore.pick();
      if (!mounted || file == null) return;
      final bytes = await UploadStore.readTextFile(file['uri'] as String);
      if (!mounted) return;
      if (bytes == null) throw StateError('Could not read file');
      final content = utf8.decode(bytes);
      if (RegExp(r'[\x00-\x08\x0e-\x1f]').hasMatch(content)) {
        throw const FormatException();
      }
      if (content.trim().isEmpty) {
        error = 'The selected file is empty.';
      } else {
        final name = (file['name'] as String? ?? 'Text file').replaceAll(
          RegExp(r'[\x00-\x1f\x7f]'),
          ' ',
        );
        final draft = [
          if (_draft.text.isNotEmpty) _draft.text,
          'File: $name\n$content',
        ].join('\n\n');
        chat.draft = draft;
        _draft.value = TextEditingValue(
          text: draft,
          selection: TextSelection.collapsed(offset: draft.length),
        );
      }
    } on FormatException {
      error = 'Choose a plain-text file encoded as UTF-8.';
    } on PlatformException catch (exception) {
      error = exception.code == 'TEXT_FILE_TOO_LARGE'
          ? 'Choose a text file of 32 KiB or smaller.'
          : 'Could not read the selected file.';
    } catch (_) {
      error = 'Could not read the selected file.';
    } finally {
      if (mounted) {
        setState(() => _insertingFile = false);
        if (error != null) {
          ScaffoldMessenger.of(context)
              .showSnackBar(SnackBar(content: Text(error)));
        }
      }
    }
  }

  Future<void> _send() async {
    final prompt = _draft.text.trim();
    if (!agentMode) {
      await chat.send(widget.session);
      return;
    }
    if (prompt.isEmpty) return;
    await Navigator.push<void>(
      context,
      MaterialPageRoute(
        builder: (_) => ModelJobsScreen(
          jobs: jobs,
          model: chat.model,
          keep: chat.keep,
          budget: chat.budget,
          initialPrompt: prompt,
          onInitialSubmitted: () {
            if (!mounted || _draft.text.trim() != prompt) return;
            chat.draft = '';
            _draft.clear();
          },
        ),
      ),
    );
  }

  Future<void> _openCode() async {
    final device = widget.device;
    if (device == null || !_connected) return;
    final prefs = await SharedPreferences.getInstance();
    if (!mounted || !_connected) return;
    final key = 'openCode.directory.${device.id}';
    final directory = await showDialog<String>(
      context: context,
      builder: (_) => _OpenCodeProjectDialog(
        initialDirectory: prefs.getString(key) ?? '~/Projects/Wirehelm',
      ),
    );
    if (!mounted || !_connected || directory == null) return;
    await prefs.setString(key, directory);
    if (!mounted || !_connected) return;
    await Navigator.push<void>(
      context,
      MaterialPageRoute(
        builder: (_) => TerminalScreen(
          device: device,
          session: widget.session,
          remoteProgram: (
            title: 'OpenCode',
            command: openCodeCommand(directory),
          ),
        ),
      ),
    );
  }

  void _terminal(String code) {
    if (!_connected) return;
    if (widget.fromTerminal) {
      Navigator.pop(context, code);
      return;
    }
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => TerminalScreen(
          device: widget.device!,
          session: widget.session,
          initialCommand: code,
        ),
      ),
    );
  }

  void _followReply() {
    final follow = !_scroll.hasClients || _scroll.position.extentAfter < 120;
    if (!follow || _followScheduled) return;
    _followScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _followScheduled = false;
      if (mounted && _scroll.hasClients) {
        _scroll.jumpTo(_scroll.position.maxScrollExtent);
      }
    });
  }

  Widget _message(String role, String content) {
    final colors = Theme.of(context).colorScheme;
    final fromUser = role == 'user';
    return Align(
      alignment: fromUser ? Alignment.centerRight : Alignment.centerLeft,
      child: Container(
        constraints: const BoxConstraints(maxWidth: 680),
        margin: EdgeInsets.only(
          left: fromUser ? 32 : 0,
          right: fromUser ? 0 : 32,
          bottom: 12,
        ),
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        decoration: BoxDecoration(
          color: fromUser ? colors.secondaryContainer : colors.surfaceContainer,
          borderRadius: BorderRadius.circular(16),
        ),
        child: !fromUser
            ? MarkdownBody(
                data: content,
                selectable: true,
                imageBuilder: (uri, title, alt) => Text(alt ?? 'Image'),
                builders: {
                  'pre': _CodeBlock(
                    widget.device == null || !_connected ? null : _terminal,
                  ),
                },
              )
            : SelectableText(
                content,
                style: TextStyle(
                  color: fromUser
                      ? colors.onSecondaryContainer
                      : colors.onSurface,
                ),
              ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final busy = chat.busy;
    return Scaffold(
      appBar: AppBar(
        title: Text(
          'Local model',
          semanticsLabel: 'Local model on ${widget.deviceName}',
        ),
        actions: [
          if (!agentMode)
            ListenableBuilder(
              listenable: widget.session,
              builder: (context, _) => PopupMenuButton<bool>(
                tooltip: 'Chat compaction',
                enabled: ready && !busy && !_insertingFile,
                icon: const Icon(Icons.compress),
                onSelected: (auto) async {
                  if (auto) {
                    await chat.setAutoCompact(!chat.autoCompact);
                  } else {
                    await chat.compact(widget.session);
                  }
                },
                itemBuilder: (_) => [
                  PopupMenuItem(
                    value: false,
                    enabled: _connected && chat.canCompact,
                    child: const Text('Compact now'),
                  ),
                  CheckedPopupMenuItem(
                    value: true,
                    checked: chat.autoCompact,
                    child: const Text('Auto-compact'),
                  ),
                ],
              ),
            ),
          IconButton(
            tooltip: 'Agent jobs',
            onPressed: !ready || !_connected
                ? null
                : () => Navigator.push(
                    context,
                    MaterialPageRoute(
                      builder: (_) => ModelJobsScreen(
                        jobs: jobs,
                        model: chat.model,
                        keep: chat.keep,
                        budget: chat.budget,
                      ),
                    ),
                  ),
            icon: const Icon(Icons.work_history_outlined),
          ),
          IconButton(
            tooltip: 'New chat',
            onPressed:
                ready &&
                    !_insertingFile &&
                    (busy ||
                        chat.messages.isNotEmpty ||
                        chat.draft.isNotEmpty ||
                        chat.error != null)
                ? chat.reset
                : null,
            icon: const Icon(Icons.add_comment_outlined),
          ),
        ],
      ),
      body: SafeArea(
        child: Column(
          children: [
            if (widget.device != null && !widget.fromTerminal)
              ListTile(
                leading: const Icon(Icons.terminal),
                title: const Text('OpenCode'),
                subtitle: const Text('Open a coding session on this PC'),
                trailing: const Icon(Icons.chevron_right),
                onTap: _connected ? _openCode : null,
              ),
            FutureBuilder<ModelInventory>(
              future: inventory,
              builder: (context, snapshot) {
                final status = snapshot.connectionState != ConnectionState.done
                    ? 'Checking Ollama…'
                    : snapshot.hasError
                    ? 'Ollama unavailable'
                    : snapshot.data!.loaded.contains(chat.model)
                    ? snapshot.data!.memory[chat.model]!
                    : snapshot.data!.installed.contains(chat.model)
                    ? 'Installed'
                    : snapshot.data!.installed.isEmpty
                    ? 'No installed models'
                    : 'Selected model unavailable';
                return ListTile(
                  leading: const Icon(Icons.memory_outlined),
                  title: const Text('Model and context'),
                  subtitle: Semantics(
                    liveRegion: changingMemory,
                    child: Text(
                      '${chat.model} · ${LocalModelChat.contextLabel(chat.budget)}\n'
                      '${widget.deviceName} · ${changingMemory ? 'Updating model memory…' : status}',
                    ),
                  ),
                  trailing: IconButton(
                    tooltip: 'Refresh models',
                    icon: const Icon(Icons.refresh),
                    onPressed: () => setState(() {
                      inventory = ModelInventory.read(
                        widget.session,
                        widget.deviceId,
                      );
                    }),
                  ),
                  onTap: !ready
                      ? null
                      : () => showModalBottomSheet<void>(
                          context: context,
                          showDragHandle: true,
                          builder: (ctx) => ListView(
                            shrinkWrap: true,
                            children: [
                              ListTile(
                                title: const Text('Models on this PC'),
                                subtitle: Text(status),
                              ),
                              for (final name
                                  in snapshot.data?.installed ?? <String>[])
                                ListTile(
                                  title: Text(name),
                                  selected: name == chat.model,
                                  enabled: !busy,
                                  subtitle: snapshot.data!.loaded.contains(name)
                                      ? const Text('Loaded in memory')
                                      : null,
                                  onTap: () async {
                                    Navigator.pop(ctx);
                                    await chat.select(name);
                                  },
                                ),
                              ListTile(
                                title: const Text('Load now'),
                                leading: const Icon(Icons.memory),
                                enabled:
                                    !changingMemory &&
                                    !busy &&
                                    (snapshot.data?.installed.contains(
                                          chat.model,
                                        ) ??
                                        false),
                                onTap: () {
                                  Navigator.pop(ctx);
                                  changeMemory('load');
                                },
                              ),
                              ListTile(
                                title: const Text('Unload now'),
                                subtitle: const Text(
                                  'Active PC jobs finish first.',
                                ),
                                leading: const Icon(Icons.eject_outlined),
                                enabled:
                                    !changingMemory &&
                                    !busy &&
                                    (snapshot.data?.loaded.contains(
                                          chat.model,
                                        ) ??
                                        false),
                                onTap: () {
                                  Navigator.pop(ctx);
                                  changeMemory('unload');
                                },
                              ),
                              ListTile(
                                title: const Text('Unload after'),
                                subtitle: DropdownButton<String>(
                                  value: chat.keep,
                                  isExpanded: true,
                                  items: LocalModelChat.idleTimes.entries
                                      .map(
                                        (e) => DropdownMenuItem(
                                          value: e.key,
                                          child: Text(e.value),
                                        ),
                                      )
                                      .toList(),
                                  onChanged: (v) {
                                    if (v != null) {
                                      Navigator.pop(ctx);
                                      chat.setKeep(v);
                                    }
                                  },
                                ),
                              ),
                              ListenableBuilder(
                                listenable: chat,
                                builder: (context, _) {
                                  final budgets = LocalModelChat.contextChoices(
                                    chat.budget,
                                  );
                                  return ListTile(
                                    title: const Text('Max context'),
                                    subtitle: DropdownButton<int>(
                                      value: chat.budget,
                                      isExpanded: true,
                                      items: [
                                        for (final budget in budgets)
                                          DropdownMenuItem(
                                            value: budget,
                                            child: Text(
                                              LocalModelChat.contextLabel(
                                                budget,
                                              ),
                                            ),
                                          ),
                                      ],
                                      onChanged: chat.busy
                                          ? null
                                          : (value) async {
                                              if (value != null) {
                                                await chat.setBudget(value);
                                              }
                                            },
                                    ),
                                  );
                                },
                              ),
                              SwitchListTile(
                                title: const Text(
                                  'Save conversation on this phone',
                                ),
                                subtitle: const Text(
                                  'Keep chat history for this PC across app restarts.',
                                ),
                                value: chat.remember,
                                onChanged: (v) async {
                                  Navigator.pop(ctx);
                                  await chat.setRemember(v);
                                },
                              ),
                            ],
                          ),
                        ),
                );
              },
            ),
            Expanded(
              child: ListView(
                controller: _scroll,
                padding: const EdgeInsets.symmetric(
                  horizontal: 16,
                  vertical: 8,
                ),
                children: [
                  for (final (i, message) in chat.messages.indexed) ...[
                    _message(message.role, message.content),
                    if (chat.replyDetails[i] case final String details)
                      Text(
                        details,
                        style: Theme.of(context).textTheme.bodySmall,
                      ),
                  ],
                  if (chat.reply.isNotEmpty)
                    _message('assistant', chat.reply.toString()),
                  if (chat.compactedMessages > 0)
                    Text(
                      'Earlier messages summarized for the model.',
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
                  if (busy && chat.reply.isEmpty)
                    Padding(
                      padding: const EdgeInsets.all(8),
                      child: Text(
                        chat.compacting
                            ? 'Compacting chat context…'
                            : 'Waiting for Ollama…',
                      ),
                    ),
                ],
              ),
            ),
            if (chat.error case final error?)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
                child: Text(
                  error,
                  style: TextStyle(color: Theme.of(context).colorScheme.error),
                ),
              ),
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: SegmentedButton<bool>(
                segments: const [
                  ButtonSegment(value: false, label: Text('Chat')),
                  ButtonSegment(value: true, label: Text('Agent')),
                ],
                selected: {agentMode},
                onSelectionChanged: busy
                    ? null
                    : (selection) =>
                          setState(() => agentMode = selection.single),
              ),
            ),
            ListenableBuilder(
              listenable: widget.session,
              builder: (context, _) => Padding(
                padding: const EdgeInsets.fromLTRB(16, 4, 12, 12),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
                    IconButton(
                      tooltip: 'Insert text file',
                      onPressed: ready && !busy && !_insertingFile
                          ? _insertTextFile
                          : null,
                      icon: _insertingFile
                          ? const SizedBox.square(
                              dimension: 18,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : const Icon(Icons.attach_file),
                    ),
                    Expanded(
                      child: TextField(
                        controller: _draft,
                        onChanged: (v) {
                          chat.draft = v;
                          setState(() {});
                        },
                        readOnly: busy,
                        minLines: 1,
                        maxLines: 5,
                        decoration: InputDecoration(
                          hintText: _connected
                              ? (agentMode
                                    ? 'Give the agent a task'
                                    : 'Message model')
                              : 'Reconnect to the PC to send',
                          border: const OutlineInputBorder(),
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    IconButton.filled(
                      tooltip: chat.compacting
                          ? 'Stop compaction'
                          : busy
                          ? 'Stop reply'
                          : 'Send message',
                      onPressed: busy
                          ? chat.stop
                          : _connected && ready && !_insertingFile
                          ? _send
                          : null,
                      icon: Icon(busy ? Icons.stop : Icons.send_outlined),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _CodeBlock extends MarkdownElementBuilder {
  final ValueChanged<String>? terminal;
  _CodeBlock(this.terminal);
  @override
  Widget visitElementAfterWithContext(
    BuildContext context,
    md.Element element,
    TextStyle? preferredStyle,
    TextStyle? parentStyle,
  ) {
    final code = element.textContent.replaceFirst(RegExp(r'\n$'), '');
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.end,
          children: [
            IconButton(
              tooltip: 'Copy code',
              icon: const Icon(Icons.copy),
              onPressed: () async {
                await Clipboard.setData(ClipboardData(text: code));
                if (context.mounted) {
                  ScaffoldMessenger.of(
                    context,
                  ).showSnackBar(const SnackBar(content: Text('Code copied')));
                }
              },
            ),
            if (terminal != null)
              IconButton(
                tooltip: 'Paste into terminal',
                icon: const Icon(Icons.terminal),
                onPressed: () => terminal!(code),
              ),
          ],
        ),
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: SelectableText(
            code,
            style: const TextStyle(fontFamily: 'monospace'),
          ),
        ),
      ],
    );
  }
}

class _OpenCodeProjectDialog extends StatefulWidget {
  const _OpenCodeProjectDialog({required this.initialDirectory});

  final String initialDirectory;

  @override
  State<_OpenCodeProjectDialog> createState() => _OpenCodeProjectDialogState();
}

class _OpenCodeProjectDialogState extends State<_OpenCodeProjectDialog> {
  final _form = GlobalKey<FormState>();
  late final _directory = TextEditingController(text: widget.initialDirectory);

  @override
  void dispose() {
    _directory.dispose();
    super.dispose();
  }

  void _open() {
    if (_form.currentState!.validate()) {
      Navigator.pop(context, _directory.text.trim());
    }
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('OpenCode project'),
    scrollable: true,
    content: Form(
      key: _form,
      child: TextFormField(
        autofocus: true,
        controller: _directory,
        autocorrect: false,
        enableSuggestions: false,
        textInputAction: TextInputAction.done,
        decoration: const InputDecoration(
          labelText: 'Project folder on the PC',
        ),
        validator: (value) => validOpenCodeDirectory(value?.trim() ?? '')
            ? null
            : 'Enter an absolute path or a path starting with ~/.',
        onFieldSubmitted: (_) => _open(),
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('Cancel'),
      ),
      FilledButton(onPressed: _open, child: const Text('Open')),
    ],
  );
}
