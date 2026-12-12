import 'package:flutter/material.dart';

import '../services/infrastructure.dart';

class InfrastructureScreen extends StatefulWidget {
  const InfrastructureScreen({super.key, required this.api});
  final Infrastructure api;
  @override
  State<InfrastructureScreen> createState() => _InfrastructureState();
}

String _time(int t) =>
    DateTime.fromMillisecondsSinceEpoch(t * 1000)
        .toLocal()
        .toString()
        .substring(0, 16);
String _pct(dynamic value) => value == null ? 'Unavailable' : '$value%';
String _top(List rows) => rows
    .map((r) => "${r['name']} · ${r['mib']} MiB · CPU ${_pct(r['cpu'])}")
    .join('\n');

class _InfrastructureState extends State<InfrastructureScreen> {
  Report? data;
  int hours = 1;
  bool busy = false;
  String? error;
  int? latency;
  Infrastructure get api => widget.api;
  @override
  void initState() {
    super.initState();
    load();
  }

  Future<void> guard(Future<void> Function() task) async {
    if (busy) return;
    setState(() {
      busy = true;
      error = null;
    });
    try {
      await task();
    } catch (e) {
      if (mounted) setState(() => error = e.toString());
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> refresh() async {
    final ping = api.latency();
    final next = await api.query('report', {'hours': hours});
    final ms = await ping;
    if (mounted) {
      setState(() {
        data = next;
        latency = ms;
      });
    }
  }

  Future<void> load() => guard(refresh);

  Future<void> info(String title, String text) async {
    if (!mounted) return;
    await showDialog<void>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text(title),
        content: SingleChildScrollView(child: SelectableText(text)),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(c),
            child: const Text('Close'),
          ),
        ],
      ),
    );
  }

  Future<void> settings() async {
    final cfg = Report.from(data!['config']);
    final save = await showDialog<bool>(
      context: context,
      builder: (c) => StatefulBuilder(
        builder: (c, update) => AlertDialog(
          title: const Text('Recording settings'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                for (final (key, label, min, max, step) in [
                  ('interval', 'Sample interval (seconds)', 10, 300, 10),
                  ('days', 'History (days)', 1, 30, 1),
                  ('ram', 'RAM alert (%)', 50, 100, 5),
                  ('disk', 'Disk alert (%)', 50, 100, 5),
                  ('temperature', 'CPU alert (°C)', 50, 110, 5),
                ]) ...[
                  Text('$label · ${cfg[key]}'),
                  Slider(
                    value: (cfg[key] as num).toDouble(),
                    min: min.toDouble(),
                    max: max.toDouble(),
                    divisions: (max - min) ~/ step,
                    onChanged: (v) => update(() => cfg[key] = v.round()),
                  ),
                ],
                const Text(
                  'High CPU or memory use shortens sampling to 5 seconds. Shorter retention removes older samples on the next cycle.',
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(c, false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(c, true),
              child: const Text('Save'),
            ),
          ],
        ),
      ),
    );
    if (save == true && mounted) {
      await guard(() async {
        data = await api.query('configure', {'config': cfg, 'hours': hours});
      });
    }
  }

  Widget metric(
    String title,
    String value, {
    num? percent,
    bool warning = false,
  }) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 7),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Wrap(
          alignment: WrapAlignment.spaceBetween,
          spacing: 10,
          children: [
            Text(title, style: Theme.of(context).textTheme.titleSmall),
            Text(value),
          ],
        ),
        if (percent != null) ...[
          const SizedBox(height: 6),
          LinearProgressIndicator(
            value: (percent / 100).clamp(0, 1),
            color: warning ? Theme.of(context).colorScheme.error : null,
            borderRadius: BorderRadius.circular(6),
          ),
        ],
      ],
    ),
  );

  Widget panel(List<Widget> children) => Card.filled(
    margin: const EdgeInsets.only(bottom: 12),
    child: Padding(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: children,
      ),
    ),
  );
  Widget heading(String title) =>
      Text(title, style: Theme.of(context).textTheme.titleMedium);

  Future<void> recorder(bool stop) async {
    if (!await _confirm(
      context,
      stop ? 'Stop recording?' : 'Enable flight recorder?',
      stop
          ? 'History stays on ${api.device.name}. Recording will stay off after login.'
          : 'Start a user service on ${api.device.name}. It saves resource readings, process names and event categories locally and starts at login.',
      stop ? 'Stop' : 'Enable',
    )) {
      return;
    }
    if (mounted) {
      await guard(() async {
        if (stop) {
          await api.stop();
        } else {
          await api.install();
        }
        await refresh();
      });
    }
  }

  List<Widget> overview(Report d) {
    final s = d['sample'] as Report;
    final cfg = d['config'] as Report;
    final gpu = s['gpu'] as List?;
    final active = d['active'] == true;
    final stale = active && d['now'] - s['t'] > cfg['interval'] * 2 + 10;
    final events = d['events'] as List;
    final trend = d['trend'] as List;
    final warnings = [
      if (s['ram'] >= cfg['ram']) 'High memory use',
      if (s['disk'] >= cfg['disk']) 'Low disk space',
      if ((s['temperature'] ?? 0) >= cfg['temperature']) 'High CPU temperature',
      if (stale) 'Recording delayed. Showing the last sample.',
    ];
    return [
      ListTile(
        contentPadding: EdgeInsets.zero,
        leading: Icon(active ? Icons.monitor_heart_outlined : Icons.speed),
        title: Text(
          active
              ? 'Recording · ${cfg["interval"]}s interval'
              : 'On-demand snapshot',
        ),
        subtitle: Text('${_time(s["t"])} · SSH latency ${latency ?? "–"} ms'),
        trailing: active
            ? IconButton(
                tooltip: 'Recording settings',
                onPressed: busy ? null : settings,
                icon: const Icon(Icons.tune),
              )
            : null,
      ),
      for (final warning in warnings)
        ListTile(
          leading: const Icon(Icons.warning_amber),
          title: Text(warning),
        ),
      if (!active || d['version'] < 2)
        FilledButton.tonalIcon(
          onPressed: busy ? null : () => recorder(false),
          icon: const Icon(Icons.fiber_manual_record),
          label: Text(active ? 'Update recorder' : 'Enable flight recorder'),
        ),
      panel([
        heading('System'),
        metric('CPU', _pct(s['cpu']), percent: s['cpu']),
        metric(
          'RAM',
          '${_pct(s["ram"])} · ${s["available"]} MiB free',
          percent: s['ram'],
          warning: s['ram'] >= cfg['ram'],
        ),
        metric(
          'Swap',
          '${s["swap"]} / ${s["swapTotal"]} MiB',
          percent: s['swapTotal'] == 0
              ? null
              : 100 * s['swap'] / s['swapTotal'],
        ),
        metric(
          'CPU temperature',
          s['temperature'] == null ? 'Unavailable' : '${s["temperature"]} °C',
        ),
        if (gpu != null) ...[
          metric(
            'GPU',
            '${_pct(gpu[0])}${gpu[1] == null ? "" : " · ${gpu[1]} °C"}',
            percent: gpu[0],
          ),
          metric(
            'VRAM',
            '${gpu[2]} / ${gpu[3]} MiB',
            percent: gpu[3] == 0 ? null : 100 * gpu[2] / gpu[3],
          ),
        ],
        metric('Uptime', '${s["uptime"] ~/ 3600}h ${s["uptime"] ~/ 60 % 60}m'),
      ]),
      panel([
        heading('Storage'),
        metric(
          'Root disk',
          '${s["free"]} GiB free · ${_pct(s["disk"])} used',
          percent: s['disk'],
          warning: s['disk'] >= cfg['disk'],
        ),
        if (s['errors'] != null)
          Text(
            'Btrfs · ${s["errors"]} cumulative device errors. Only increases trigger alerts.',
          ),
        TextButton.icon(
          icon: const Icon(Icons.shield_outlined),
          label: const Text('Check SMART & scrub status'),
          onPressed: busy
              ? null
              : () => guard(() async {
                  final result = await api.storage(context, d['disks']);
                  if (result != null) {
                    await info(
                      'Storage health',
                      result.isEmpty ? 'No results available.' : result,
                    );
                  }
                }),
        ),
      ]),
      panel([
        heading('History'),
        Wrap(
          spacing: 6,
          children: [
            for (final e in {1: '1h', 24: '24h', 168: '7d', 720: '30d'}.entries)
              ChoiceChip(
                label: Text(e.value),
                selected: hours == e.key,
                onSelected: busy
                    ? null
                    : (_) {
                        hours = e.key;
                        load();
                      },
              ),
          ],
        ),
        if (trend.isEmpty)
          const Text('No samples in this period.')
        else ...[
          const SizedBox(height: 10),
          for (final (index, label, color) in [
            (1, 'CPU', Colors.blue),
            (2, 'RAM', Colors.orange),
            (3, 'GPU', Colors.teal),
          ])
            if (trend.any((r) => r[index] != null)) ...[
              Text(
                '$label · peak ${_pct(trend.map((r) => r[index] as num?).nonNulls.reduce((a, b) => a > b ? a : b))}',
              ),
              SizedBox(
                height: 48,
                child: CustomPaint(
                  painter: _Trend(trend, index, color, d['now'], hours),
                ),
              ),
            ],
          Text(
            'Peak usage per interval · gaps indicate missing samples.',
            style: Theme.of(context).textTheme.bodySmall,
          ),
          TextButton.icon(
            onPressed: busy
                ? null
                : () => guard(() async {
                    final result = await api.query('export', {'hours': hours});
                    await info(
                      'Report saved on ${api.device.name}',
                      result['path'],
                    );
                  }),
            icon: const Icon(Icons.download_outlined),
            label: const Text('Export report on host'),
          ),
        ],
      ]),
      heading('Incidents & events'),
      if (!d['journalAccess'])
        const Text(
          'System journal access is limited. Some events may be missing.',
        ),
      if (events.isEmpty) const Text('No events recorded in this period.'),
      for (final e in events)
        ListTile(
          contentPadding: EdgeInsets.zero,
          title: Text(e[1]),
          subtitle: Text(_time(e[0])),
          trailing: const Icon(Icons.chevron_right),
          onTap: busy
              ? null
              : () => guard(() async {
                  final rows =
                      (await api.query('incident', {'time': e[0]}))['samples']
                          as List;
                  await info(
                    e[1],
                    rows.isEmpty
                        ? 'No nearby samples available.'
                        : rows
                              .map(
                                (r) =>
                                    '${_time(r["t"])} · ${r["t"] - e[0]}s\nCPU ${_pct(r["cpu"])} · RAM ${_pct(r["ram"])}\nTop memory\n${_top(r["topRam"])}\nTop CPU\n${_top(r["topCpu"])}',
                              )
                              .join('\n\n'),
                  );
                }),
        ),
      if (active)
        TextButton(
          onPressed: busy ? null : () => recorder(true),
          child: const Text('Stop recording'),
        ),
    ];
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: Text(api.device.name),
      actions: [
        IconButton(
          tooltip: 'Refresh',
          onPressed: busy ? null : load,
          icon: const Icon(Icons.refresh),
        ),
      ],
    ),
    body: RefreshIndicator(
      onRefresh: load,
      child: ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.all(16),
        children: [
          Text(
            'Infrastructure',
            style: Theme.of(context).textTheme.headlineSmall,
          ),
          if (busy) const LinearProgressIndicator(),
          if (error != null)
            Text(
              error!,
              style: TextStyle(color: Theme.of(context).colorScheme.error),
            ),
          Wrap(
            spacing: 8,
            children: [
              for (final processes in [true, false])
                ActionChip(
                  avatar: Icon(
                    processes
                        ? Icons.memory
                        : Icons.settings_applications_outlined,
                  ),
                  label: Text(processes ? 'Processes' : 'Services'),
                  onPressed: busy
                      ? null
                      : () => Navigator.push(
                          context,
                          MaterialPageRoute(
                            builder: (_) => _Manager(api, processes),
                          ),
                        ),
                ),
            ],
          ),
          if (data != null) ...overview(data!),
        ],
      ),
    ),
  );
}

class _Trend extends CustomPainter {
  _Trend(this.rows, this.column, this.color, this.now, this.hours);
  final List rows;
  final int column, now, hours;
  final Color color;
  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = color
      ..strokeWidth = size.width / 120;
    for (final r in rows) {
      if (r[column] == null) continue;
      final x = size.width * (1 - (now - r[0]) / (hours * 3600));
      canvas.drawLine(
        Offset(x, size.height - 2),
        Offset(x, (size.height - 4) * (1 - r[column] / 100)),
        paint,
      );
    }
  }

  @override
  bool shouldRepaint(_Trend old) =>
      old.rows != rows || old.color != color || old.hours != hours;
}

Future<bool> _confirm(
  BuildContext context,
  String title,
  String text,
  String action,
) async =>
    await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text(title),
        content: Text(text),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(c, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(c, true),
            child: Text(action),
          ),
        ],
      ),
    ) ??
    false;

class _Manager extends StatefulWidget {
  const _Manager(this.api, this.processes);
  final Infrastructure api;
  final bool processes;
  @override
  State<_Manager> createState() => _ManagerState();
}

class _ManagerState extends State<_Manager> {
  List rows = [];
  String search = '', sort = 'mib';
  String? error;
  bool busy = false;
  @override
  void initState() {
    super.initState();
    reload();
  }

  Future<void> reload([Future<void> Function()? action]) async {
    if (busy) return;
    setState(() {
      busy = true;
      error = null;
    });
    try {
      if (action != null) await action();
      if (!mounted) return;
      final response = await widget.api.query(
        widget.processes ? 'processes' : 'services',
      );
      rows = response['rows'] as List;
    } catch (e) {
      error = e.toString();
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> perform(Report row, String action) async {
    final name = row['name'];
    if (action == 'Logs') {
      await reload(() async {
        final text =
            (await widget.api.query('logs', {'unit': name}))['log'] as String;
        if (mounted) {
          await showDialog<void>(
            context: context,
            builder: (c) => AlertDialog(
              title: Text(name),
              content: SingleChildScrollView(
                child: SelectableText(
                  text.isEmpty ? 'No accessible entries.' : text,
                ),
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(c),
                  child: const Text('Close'),
                ),
              ],
            ),
          );
        }
      });
      return;
    }
    final target = widget.processes ? '$name (PID ${row["pid"]})' : name;
    if (!await _confirm(
          context,
          '$action $target?',
          'This can interrupt work or disconnect ${widget.api.device.name}.',
          action,
        ) ||
        !mounted) {
      return;
    }
    await reload(() async {
      final api = widget.api;
      if (widget.processes) {
        if (!await api.authorize() || !mounted) return;
        await api.query('terminate', {
          'pid': row['pid'],
          'start': row['start'],
        });
      } else if (!await api.service(context, name, action.toLowerCase())) {
        return;
      }
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              widget.processes
                  ? 'Termination requested for $target.'
                  : '$action completed for $target.',
            ),
          ),
        );
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final proc = widget.processes;
    final visible = rows
        .where((r) => r['name'].toString().toLowerCase().contains(search))
        .toList();
    if (proc) {
      visible.sort(
        (a, b) => (b[sort] as num? ?? -1).compareTo(a[sort] as num? ?? -1),
      );
    } else {
      visible.sort(
        (a, b) => a['state'] == b['state']
            ? a['name'].toString().compareTo(b['name'])
            : a['state'] == 'failed'
            ? -1
            : b['state'] == 'failed'
            ? 1
            : a['state'].toString().compareTo(b['state']),
      );
    }
    return Scaffold(
      appBar: AppBar(
        title: Text(proc ? 'Processes' : 'System services'),
        actions: [
          IconButton(
            tooltip: 'Refresh',
            onPressed: busy ? null : () => reload(),
            icon: const Icon(Icons.refresh),
          ),
        ],
      ),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.all(12),
            child: TextField(
              decoration: const InputDecoration(
                labelText: 'Search by name',
                prefixIcon: Icon(Icons.search),
              ),
              onChanged: (s) => setState(() => search = s.toLowerCase()),
            ),
          ),
          if (proc)
            SegmentedButton<String>(
              segments: const [
                ButtonSegment(value: 'mib', label: Text('Memory')),
                ButtonSegment(value: 'cpu', label: Text('CPU')),
              ],
              selected: {sort},
              onSelectionChanged: (s) => setState(() => sort = s.first),
            ),
          if (busy) const LinearProgressIndicator(),
          if (error != null)
            Text(
              error!,
              maxLines: 4,
              style: TextStyle(color: Theme.of(context).colorScheme.error),
            ),
          if (!busy && visible.isEmpty) const Text('No matching entries.'),
          Expanded(
            child: ListView.builder(
              itemCount: visible.length,
              itemBuilder: (c, i) {
                final r = visible[i] as Report;
                return ListTile(
                  title: Text(r['name']),
                  subtitle: Text(
                    proc
                        ? 'PID ${r["pid"]} · ${r["mib"]} MiB · CPU ${_pct(r["cpu"])}'
                        : '${r["state"]} · ${r["detail"]}',
                  ),
                  trailing: PopupMenuButton<String>(
                    enabled: !busy,
                    onSelected: (a) => perform(r, a),
                    itemBuilder: (_) => [
                      for (final label
                          in proc
                              ? ['Terminate']
                              : ['Logs', 'Start', 'Stop', 'Restart'])
                        PopupMenuItem(value: label, child: Text(label)),
                    ],
                  ),
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}
