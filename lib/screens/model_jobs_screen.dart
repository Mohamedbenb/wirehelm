import 'dart:async';

import 'package:flutter/material.dart';

import '../services/model_jobs.dart';
import '../services/local_model_chat.dart';

class ModelJobsScreen extends StatefulWidget {
  const ModelJobsScreen({
    super.key,
    required this.jobs,
    required this.model,
    required this.keep,
    required this.budget,
    this.initialPrompt,
    this.onInitialSubmitted,
  });
  final ModelJobs jobs;
  final String model, keep;
  final int budget;
  final String? initialPrompt;
  final VoidCallback? onInitialSubmitted;
  @override
  State<ModelJobsScreen> createState() => _ModelJobsState();
}

class _ModelJobsState extends State<ModelJobsScreen>
    with WidgetsBindingObserver {
  final draft = TextEditingController();
  final drafts = <String, String>{};
  final jobSettings = <String, ({String model, int budget})>{};
  final submittedActions = <String, String>{};
  late String jobModel = widget.model;
  late int jobBudget = widget.budget;
  bool get active => const {'running', 'stopping'}.contains(info['state']);
  String? id, error, token, pendingText;
  bool fresh = false, sending = false;
  List<dynamic> jobs = [], turns = [];
  Map<String, dynamic> info = {};
  int generation = 0;
  Timer? timer;
  bool foreground = true;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    if (widget.initialPrompt case final String prompt) {
      id = ModelJobs.newId();
      fresh = true;
      draft.text = prompt;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) unawaited(send());
      });
    } else {
      refresh();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    timer?.cancel();
    draft.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    foreground = state == AppLifecycleState.resumed;
    if (foreground) {
      refresh();
    } else {
      timer?.cancel();
    }
  }

  Future<void> refresh({bool earlier = false}) async {
    timer?.cancel();
    final current = ++generation;
    if (fresh) return;
    final selected = id;
    try {
      final data = await widget.jobs.call(
        selected == null
            ? {'op': 'list'}
            : {
                'op': 'get',
                'id': selected,
                if (earlier && turns.isNotEmpty) 'before': turns.first['turn'],
              },
      );
      if (!mounted || current != generation) return;
      setState(() {
        error = null;
        if (selected == null) {
          jobs = data['jobs'];
        } else {
          final rows = data['turns'] as List;
          if (earlier) {
            turns = [...rows, ...turns];
          } else {
            final retained = turns
                .where((t) => rows.isNotEmpty && t['turn'] < rows.first['turn'])
                .toList();
            if (retained.isNotEmpty) data['more'] = info['more'];
            turns = [...retained, ...rows];
          }
          if (!jobSettings.containsKey(selected)) {
            final settings = data['settings'];
            if (settings is Map &&
                settings['model'] is String &&
                settings['ctx'] is int) {
              jobModel = settings['model'] as String;
              jobBudget = settings['ctx'] as int;
              jobSettings[selected] = (model: jobModel, budget: jobBudget);
            }
          }
          info = data;
        }
      });
      if (foreground &&
          (selected == null
              ? jobs.any(
                  (j) => const {'running', 'stopping'}.contains(j['state']),
                )
              : active)) {
        timer = Timer(const Duration(seconds: 3), refresh);
      }
    } catch (e) {
      if (mounted && current == generation) setState(() => error = '$e');
    }
  }

  void open(String? selected, {bool create = false}) {
    if (id != null) drafts[id!] = draft.text;
    timer?.cancel();
    generation++;
    setState(() {
      id = selected;
      jobModel = jobSettings[selected]?.model ?? widget.model;
      jobBudget = jobSettings[selected]?.budget ?? widget.budget;
      fresh = create;
      info = {};
      turns = [];
      error = null;
      token = pendingText = null;
      draft.text = drafts[selected] ?? '';
    });
    if (!create) refresh();
  }

  Future<void> send() async {
    final prompt = draft.text.trim();
    if (prompt.isEmpty || sending || id == null) return;
    if (prompt != pendingText) {
      token = ModelJobs.newId();
      pendingText = prompt;
    }
    setState(() => sending = true);
    try {
      await widget.jobs.call({
        'op': 'send',
        'id': id,
        'token': token,
        'prompt': prompt,
        'model': jobModel,
        'keep': widget.keep,
        'ctx': jobBudget,
      });
      if (!mounted) return;
      if (fresh) widget.onInitialSubmitted?.call();
      setState(() {
        fresh = false;
        token = pendingText = null;
        draft.clear();
      });
      await refresh();
    } catch (e) {
      if (mounted) setState(() => error = '$e');
    } finally {
      if (mounted) setState(() => sending = false);
    }
  }

  Future<String?> chooseModel({String? excluding}) async {
    try {
      final inventory = await ModelInventory.read(
        widget.jobs.session,
        widget.jobs.deviceId,
      );
      if (!mounted) return null;
      final choices = inventory.installed
          .where((model) => model != excluding)
          .toList();
      if (choices.isEmpty) {
        setState(() => error = 'There is no other installed model to select.');
        return null;
      }
      return await showModalBottomSheet<String>(
        context: context,
        showDragHandle: true,
        builder: (context) => SafeArea(
          child: ListView(
            shrinkWrap: true,
            children: [
              ListTile(
                title: Text(
                  excluding == null
                      ? 'Model for this job'
                      : 'Second-opinion model',
                ),
              ),
              for (final model in choices)
                ListTile(
                  title: Text(model),
                  selected: excluding == null && model == jobModel,
                  onTap: () => Navigator.pop(context, model),
                ),
            ],
          ),
        ),
      );
    } catch (e) {
      if (mounted) setState(() => error = '$e');
      return null;
    }
  }

  Future<void> chooseContext() async {
    final budget = await showDialog<int>(
      context: context,
      builder: (context) => SimpleDialog(
        title: const Text('Max context for this job'),
        children: [
          for (final count in LocalModelChat.contextChoices(jobBudget))
            SimpleDialogOption(
              onPressed: () => Navigator.pop(context, count),
              child: Text(LocalModelChat.contextLabel(count)),
            ),
        ],
      ),
    );
    if (!mounted || budget == null || id == null) return;
    setState(() {
      jobBudget = budget;
      jobSettings[id!] = (model: jobModel, budget: jobBudget);
    });
  }

  Future<void> selectJobModel() async {
    final model = await chooseModel();
    if (!mounted || model == null || id == null) return;
    setState(() {
      jobModel = model;
      jobSettings[id!] = (model: jobModel, budget: jobBudget);
    });
  }

  Future<void> performAction(String op, int turn, {String? model}) async {
    if (sending || id == null) return;
    final actionKey = '$id:$op:$turn:${model ?? jobModel}:$jobBudget';
    setState(() => sending = true);
    try {
      await widget.jobs.call({
        'op': op,
        'id': id,
        'turn': turn,
        if (op != 'stop') ...{
          'token': submittedActions.putIfAbsent(actionKey, ModelJobs.newId),
          'model': model ?? jobModel,
          'keep': widget.keep,
          'ctx': jobBudget,
        },
      });
      submittedActions.remove(actionKey);
      if (mounted) await refresh();
    } catch (e) {
      if (mounted) setState(() => error = '$e');
    } finally {
      if (mounted) setState(() => sending = false);
    }
  }

  Future<void> secondOpinion(Map turn) async {
    final model = await chooseModel(excluding: turn['model'] as String?);
    if (mounted && model != null && !active) {
      await performAction('opinion', turn['turn'] as int, model: model);
    }
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: id == null,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && !sending) open(null);
      },
      child: Scaffold(
        appBar: AppBar(
          title: Text(id == null ? 'Agent jobs' : info['title'] ?? 'New job'),
          actions: [
            if (!fresh)
              IconButton(
                tooltip: 'Refresh',
                icon: const Icon(Icons.refresh),
                onPressed: sending ? null : () => refresh(),
              ),
            if (id == null)
              IconButton(
                tooltip: 'New job',
                icon: const Icon(Icons.add),
                onPressed: () => open(ModelJobs.newId(), create: true),
              ),
          ],
        ),
        body: SafeArea(
          child: Column(
            children: [
              if (id != null)
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                  child: Row(
                    children: [
                      Expanded(
                        child: TextButton(
                          onPressed: active || sending ? null : selectJobModel,
                          child: Text(
                            jobModel,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                      ),
                      TextButton(
                        onPressed: active || sending ? null : chooseContext,
                        child: Text(LocalModelChat.contextLabel(jobBudget)),
                      ),
                    ],
                  ),
                ),
              if (error != null)
                Padding(
                  padding: const EdgeInsets.all(12),
                  child: SelectableText(error!),
                ),
              Expanded(
                child: id == null
                    ? ListView(
                        children: [
                          if (jobs.isEmpty)
                            const ListTile(
                              title: Text('Start an agent job'),
                              subtitle: Text(
                                'Ask the agent to inspect a project, search the public web or check your devices. Results stay on the PC after you disconnect.',
                              ),
                            ),
                          for (final j in jobs)
                            ListTile(
                              title: Text(j['title']),
                              subtitle: Text(j['state']),
                              onTap: () => open(j['id']),
                            ),
                        ],
                      )
                    : ListView(
                        padding: const EdgeInsets.all(12),
                        children: [
                          if (fresh)
                            Text(
                              'Use $jobModel to run tools on this PC. The transcript and action logs are saved on this PC.',
                            ),
                          if ((info['summaryThrough'] ?? 0) > 0)
                            Text(
                              'Earlier turns summarized through turn ${info['summaryThrough']}',
                            ),
                          if (info['more'] == true)
                            TextButton(
                              onPressed: () => refresh(earlier: true),
                              child: const Text('Earlier turns'),
                            ),
                          for (final t in turns)
                            Card(
                              child: Padding(
                                padding: const EdgeInsets.all(12),
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    SelectableText(
                                      t['prompt'],
                                      style: Theme.of(context)
                                          .textTheme
                                          .titleMedium,
                                    ),
                                    Text(
                                      [
                                        if (t['opinion_of'] != null)
                                          'Second opinion on turn ${t['opinion_of']}',
                                        if (t['retry_of'] != null)
                                          'Retry of turn ${t['retry_of']}',
                                        if (t['model'] != null) t['model'],
                                        if (t['prompt_tokens'] != null &&
                                            t['ctx'] != null)
                                          "${t['prompt_tokens']} / ${t['ctx']} prompt tokens",
                                      ].whereType<String>().join(' · '),
                                      style: Theme.of(context)
                                          .textTheme
                                          .bodySmall,
                                    ),
                                    for (final a in t['actions'])
                                      ExpansionTile(
                                        title: Text(
                                          (a['name'] as String).replaceAll(
                                            '_',
                                            ' ',
                                          ),
                                        ),
                                        subtitle: Text(a['state']),
                                        children: [
                                          SelectableText(
                                            [
                                              if ((a['arguments'] as Map?)
                                                      ?.isNotEmpty ==
                                                  true)
                                                a['arguments'].toString(),
                                              a['preview'],
                                              a['log'],
                                            ].whereType<String>().join('\n'),
                                          ),
                                        ],
                                      ),
                                    SelectableText(
                                      t['answer'] ??
                                          t['error'] ??
                                          (t == turns.last
                                              ? info['state']
                                              : t['state']) ??
                                          '',
                                    ),
                                    if (!active && t['state'] == 'complete')
                                      TextButton(
                                        onPressed: sending
                                            ? null
                                            : () => secondOpinion(t),
                                        child: const Text(
                                          'Request second opinion',
                                        ),
                                      ),
                                    if (t == turns.last &&
                                        const {
                                          'failed',
                                          'interrupted',
                                          'stopped',
                                        }.contains(info['state']))
                                      TextButton(
                                        onPressed: sending
                                            ? null
                                            : () => performAction(
                                                'retry',
                                                t['turn'],
                                              ),
                                        child: const Text('Retry'),
                                      ),
                                  ],
                                ),
                              ),
                            ),
                        ],
                      ),
              ),
              if (id != null)
                Padding(
                  padding: const EdgeInsets.all(12),
                  child: Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: draft,
                          readOnly: sending,
                          minLines: 1,
                          maxLines: 4,
                          decoration: InputDecoration(
                            labelText: fresh ? 'Job instructions' : 'Follow-up',
                            border: const OutlineInputBorder(),
                          ),
                        ),
                      ),
                      if (active && turns.isNotEmpty)
                        IconButton(
                          tooltip: 'Stop job',
                          onPressed: sending || info['state'] == 'stopping'
                              ? null
                              : () => performAction('stop', turns.last['turn']),
                          icon: const Icon(Icons.stop),
                        )
                      else
                        IconButton(
                          tooltip: 'Run on PC',
                          onPressed: sending || active ? null : send,
                          icon: const Icon(Icons.send),
                        ),
                    ],
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}
