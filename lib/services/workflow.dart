import 'dart:async';
import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

enum WorkflowState { waiting, running, complete, failed, cancelled, timedOut }

class WorkflowStep {
  final String label;
  final Duration timeout;
  final Future<void> Function(bool Function() cancelled) execute;
  // Only opt in for operations that can safely overlap a late response.
  final bool retryTimeout;

  const WorkflowStep(
    this.label,
    this.timeout,
    this.execute, {
    this.retryTimeout = false,
  });
}

class WorkflowRun {
  final String name;
  final List<WorkflowStep> steps;
  final DateTime started = DateTime.now();
  final states = <WorkflowState>[];
  final attempts = <int>[];
  int current = 0;

  WorkflowRun(this.name, this.steps) {
    states.addAll(List.filled(steps.length, WorkflowState.waiting));
    attempts.addAll(List.filled(steps.length, 0));
  }

  String get stage => steps[current].label;

  Future<void> run({
    required bool Function() cancelled,
    required void Function() changed,
  }) async {
    if (states.first != WorkflowState.waiting) {
      throw StateError('Run already started');
    }
    for (var i = 0; i < steps.length; i++) {
      current = i;
      final step = steps[i];
      while (true) {
        var expired = false;
        bool stopped() => expired || cancelled();
        if (cancelled()) {
          states[i] = WorkflowState.cancelled;
          changed();
          return;
        }
        states[i] = WorkflowState.running;
        attempts[i]++;
        changed();
        try {
          await step.execute(stopped).timeout(step.timeout);
          states[i] = cancelled()
              ? WorkflowState.cancelled
              : WorkflowState.complete;
        } catch (error) {
          if (cancelled()) {
            states[i] = WorkflowState.cancelled;
          } else if (error is TimeoutException) {
            if (step.retryTimeout && attempts[i] == 1) continue;
            states[i] = WorkflowState.timedOut;
            throw StateError(
              '$stage timed out. Check the connection and retry.',
            );
          } else {
            states[i] = WorkflowState.failed;
            rethrow;
          }
        } finally {
          expired = true;
          changed();
        }
        if (states[i] == WorkflowState.cancelled) return;
        break;
      }
    }
  }

  // Persist fixed labels and outcomes only. SSH output can contain private data.
  String summary() {
    final lines = [
      for (var i = 0; i < steps.length; i++)
        if (states[i] != WorkflowState.waiting)
          '${steps[i].label} · ${states[i] == WorkflowState.timedOut ? "timed out" : states[i].name}${attempts[i] > 1 ? " (retried)" : ""}',
    ];
    return '$name · ${started.toString().substring(0, 16)}\n${lines.join("\n")}';
  }
}

class WorkflowHistory {
  final String key;
  WorkflowHistory(List<String> scope)
    : key = 'workflow_history_${jsonEncode(scope)}';

  Future<List<String>> read() async =>
      (await SharedPreferences.getInstance()).getStringList(key) ?? [];

  Future<bool> add(WorkflowRun run) async {
    final prefs = await SharedPreferences.getInstance();
    final previous = prefs.getStringList(key) ?? [];
    return prefs.setStringList(key, [run.summary(), ...previous.take(19)]);
  }
}
