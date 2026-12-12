import 'package:flutter/material.dart';

import '../services/infrastructure.dart';
import '../widgets/edge_panel_control_toggle.dart';

class WorkflowsScreen extends StatefulWidget {
  const WorkflowsScreen({super.key, required this.api});
  final Infrastructure api;

  @override
  State<WorkflowsScreen> createState() => _WorkflowsScreenState();
}

class _WorkflowsScreenState extends State<WorkflowsScreen> {
  Report? data;
  bool busy = false;
  String? message;
  bool setup = false;

  @override
  void initState() {
    super.initState();
    refresh();
  }

  Future<void> refresh({Future<String?> Function()? operation}) async {
    if (busy) return;
    setState(() {
      busy = true;
      message = null;
    });
    try {
      final result = await operation?.call();
      if (data == null) {
        final status = await widget.api.query('report');
        setup = status['installed'] != true || status['version'] < 3;
      }
      if (!setup) data = await widget.api.query('workflows');
      message = result;
    } catch (error) {
      message = error.toString();
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> edit([Report? plan]) async {
    final draft = await Navigator.push<Report>(
      context,
      MaterialPageRoute(
        builder: (_) => _Editor(catalog: data!, plan: plan),
      ),
    );
    if (draft == null || !mounted) return;
    await refresh(
      operation: () async {
        await widget.api.query('workflowSave', draft);
        return 'Workflow saved.';
      },
    );
  }

  Future<void> remove(Report plan) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Delete ${plan['name']}?'),
        content: const Text(
          'This stops future runs. Existing history stays on the host.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    await refresh(
      operation: () async {
        await widget.api.query('workflowDelete', {
          'id': plan['id'],
          'revision': plan['revision'],
        });
        return 'Workflow deleted.';
      },
    );
  }

  Widget planTile(Report plan) => Card(
    child: ListTile(
      title: Text(plan['name']),
      subtitle: Text(
        "${data!['triggers'][plan['trigger']]} · ${plan['steps'].length} steps",
      ),
      onTap: busy ? null : () => edit(plan),
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          IconButton(
            tooltip: 'Run now',
            icon: const Icon(Icons.play_arrow),
            onPressed: busy
                ? null
                : () => refresh(
                    operation: () async {
                      final run = await widget.api.query('workflowRun', {
                        'id': plan['id'],
                        'revision': plan['revision'],
                      });
                      return run['steps'].last['state'] == 'failed'
                          ? 'Run failed. See history.'
                          : 'Run finished.';
                    },
                  ),
          ),
          IconButton(
            tooltip: 'Delete workflow',
            icon: const Icon(Icons.delete_outline),
            onPressed: busy ? null : () => remove(plan),
          ),
        ],
      ),
    ),
  );

  Widget historyTile(Report run) {
    final date = DateTime.fromMillisecondsSinceEpoch(run['time'] * 1000);
    final failed = run['steps'].last['state'] == 'failed';
    return ExpansionTile(
      title: Text(run['name']),
      leading: Icon(failed ? Icons.error_outline : Icons.history),
      subtitle: Text(
        "${date.toString().substring(0, 16)} · ${data!['triggers'][run['trigger']]}",
      ),
      children: [
        for (final row in run['steps'])
          ListTile(
            title: Text("${row['label']} · ${row['state']}"),
            subtitle: Text(
              "${row['detail']}${row['attempts'] > 1 ? ' · retried' : ''}",
            ),
          ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: const Text('Workflows'),
      actions: [
        IconButton(
          onPressed: busy ? null : refresh,
          tooltip: 'Refresh',
          icon: const Icon(Icons.refresh),
        ),
      ],
    ),
    body: ListView(
      padding: const EdgeInsets.all(16),
      children: [
        if (busy) const LinearProgressIndicator(),
        if (message != null) Text(message!),
        if (setup || data?['active'] == false) ...[
          const Text(
            'Enable or update the Linux flight recorder to run schedules and respond to events while your phone is offline. This starts recording at login.',
          ),
          FilledButton(
            onPressed: busy
                ? null
                : () => refresh(
                    operation: () async {
                      await widget.api.install();
                      setup = false;
                      return 'Recorder enabled.';
                    },
                  ),
            child: const Text('Enable or update recorder'),
          ),
        ],
        if (data != null) ...[
          if (widget.api.device.commandProfile == 'cachyos')
            EdgePanelControlToggle(
              control: EdgePanelControl.workflows,
              deviceId: widget.api.device.id,
            ),
          FilledButton.icon(
            onPressed: busy ? null : () => edit(),
            icon: const Icon(Icons.add),
            label: const Text('New workflow'),
          ),
          for (final plan in data!['plans']) planTile(plan),
          const SizedBox(height: 20),
          Text('Run history', style: Theme.of(context).textTheme.titleMedium),
          if (data!['history'].isEmpty) const Text('No runs yet.'),
          for (final run in data!['history']) historyTile(run),
        ],
      ],
    ),
  );
}

class _Editor extends StatefulWidget {
  const _Editor({required this.catalog, required this.plan});
  final Report catalog;
  final Report? plan;
  @override
  State<_Editor> createState() => _EditorState();
}

class _EditorState extends State<_Editor> {
  late final name = TextEditingController(text: widget.plan?['name']);
  late String trigger = widget.plan?['trigger'] ?? 'manual';
  late final steps = <Report>[
    for (final step in widget.plan?['steps'] ?? []) Report.from(step),
  ];

  @override
  void dispose() {
    name.dispose();
    super.dispose();
  }

  Widget choice(
    String label,
    String key,
    String value,
    void Function(String) update,
  ) => DropdownButtonFormField<String>(
    initialValue: value,
    isExpanded: true,
    decoration: InputDecoration(labelText: label),
    items: [
      for (final item in (widget.catalog[key] as Map).entries)
        DropdownMenuItem<String>(value: item.key, child: Text(item.value)),
    ],
    onChanged: (selected) => setState(() => update(selected!)),
  );

  Widget stepCard(int i) {
    final step = steps[i];
    return Card(
      key: ObjectKey(step),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(widget.catalog['actions'][step['action']]),
                ),
                IconButton(
                  tooltip: 'Move up',
                  icon: const Icon(Icons.arrow_upward),
                  onPressed: i == 0
                      ? null
                      : () => setState(
                          () => steps.insert(i - 1, steps.removeAt(i)),
                        ),
                ),
                IconButton(
                  tooltip: 'Remove step',
                  icon: const Icon(Icons.close),
                  onPressed: () => setState(() => steps.removeAt(i)),
                ),
              ],
            ),
            choice(
              'Run when',
              'conditions',
              step['condition'],
              (v) => step['condition'] = v,
            ),
            if (step['action'] != 'notify')
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('Retry once on failure'),
                value: step['retry'],
                onChanged: (v) => setState(() => step['retry'] = v),
              ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: Text(widget.plan == null ? 'New workflow' : 'Edit workflow'),
    ),
    body: ListView(
      padding: const EdgeInsets.all(16),
      children: [
        TextField(
          controller: name,
          maxLength: 48,
          decoration: const InputDecoration(labelText: 'Name'),
          onChanged: (_) => setState(() {}),
        ),
        choice('Trigger', 'triggers', trigger, (v) => trigger = v),
        const SizedBox(height: 16),
        for (var i = 0; i < steps.length; i++) stepCard(i),
        if (steps.length < 8)
          PopupMenuButton<String>(
            tooltip: 'Add step',
            onSelected: (value) => setState(
              () => steps.add({
                'action': value,
                'condition': 'always',
                'retry': false,
              }),
            ),
            itemBuilder: (_) => [
              for (final entry in (widget.catalog['actions'] as Map).entries)
                PopupMenuItem(value: entry.key, child: Text(entry.value)),
            ],
            child: const ListTile(
              leading: Icon(Icons.add),
              title: Text('Add step'),
            ),
          ),
        FilledButton(
          onPressed: steps.isEmpty || name.text.trim().isEmpty
              ? null
              : () => Navigator.pop(context, <String, dynamic>{
                  ...?widget.plan,
                  'name': name.text.trim(),
                  'trigger': trigger,
                  'steps': steps,
                }),
          child: const Text('Save workflow'),
        ),
      ],
    ),
  );
}
