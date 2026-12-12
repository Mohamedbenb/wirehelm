import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:remote_control/services/workflow.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  const limit = Duration(seconds: 1);
  test(
    'only the safe timed-out check retries and late results expire',
    () async {
      final tokens = <bool Function()>[];
      final run = WorkflowRun('Wake', [
        WorkflowStep('Check', limit, (stop) async {
          tokens.add(stop);
          if (tokens.length == 1) throw TimeoutException('late');
        }, retryTimeout: true),
        WorkflowStep(
          'Wake',
          limit,
          (_) async => throw TimeoutException('late'),
        ),
        WorkflowStep('Sign in', limit, (_) async => fail('unexpected sign in')),
      ]);
      await expectLater(
        run.run(cancelled: () => false, changed: () {}),
        throwsStateError,
      );
      expect(tokens.first(), isTrue);
      expect(run.attempts, [2, 1, 0]);
      expect(run.states, [
        WorkflowState.complete,
        WorkflowState.timedOut,
        WorkflowState.waiting,
      ]);
    },
  );

  test(
    'cancellation stops later steps and history is bounded per target',
    () async {
      SharedPreferences.setMockInitialValues({});
      var cancelled = false;
      final run = WorkflowRun('Desktop', [
        WorkflowStep('Unlock', limit, (_) async {
          cancelled = true;
        }),
        WorkflowStep('Launch', limit, (_) async => fail('unexpected launch')),
      ]);
      await run.run(cancelled: () => cancelled, changed: () {});
      final history = WorkflowHistory(['pi', 'pc']);
      for (var i = 0; i < 21; i++) {
        await history.add(run);
      }
      final entries = await history.read();
      expect(entries, hasLength(20));
      expect(entries.first, contains('Unlock · cancelled'));
      expect(entries.first, isNot(contains('Launch')));
      expect(await WorkflowHistory(['pi', 'other']).read(), isEmpty);
    },
  );
}
