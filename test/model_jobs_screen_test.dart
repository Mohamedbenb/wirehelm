import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:remote_control/screens/model_jobs_screen.dart';
import 'package:remote_control/services/model_jobs.dart';

class _Worker extends Fake implements ModelJobs {
  final calls = <Map<String, Object?>>[];
  bool lostAck = true;
  @override
  Future<Map<String, dynamic>> call(Map<String, Object?> request) async {
    calls.add(request);
    switch (request['op']) {
      case 'list':
        return {'jobs': []};
      case 'send':
        if (lostAck) {
          lostAck = false;
          throw StateError('Test connection interrupted.');
        }
        return {'id': request['id']};
      case 'get':
        return {
          'title': 'Check disk',
          'state': 'complete',
          'turns': [
            {
              'turn': 1,
              'prompt': 'Check disk',
              'answer': 'Disk checked.',
              'actions': [
                {
                  'name': 'disk_space',
                  'state': 'complete',
                  'preview': '42 bytes free',
                  'log': '/tmp/example.log',
                },
              ],
            },
          ],
        };
      default:
        throw UnsupportedError('unexpected request');
    }
  }
}

void main() {
  testWidgets('agent submits a project prompt through the ordinary job API', (
    tester,
  ) async {
    final worker = _Worker()..lostAck = false;
    const prompt =
        'Inspect /home/demo/Projects/example and report what you find';
    await tester.pumpWidget(
      MaterialApp(
        home: ModelJobsScreen(
          jobs: worker,
          model: 'local',
          keep: '5m',
          budget: 16384,
          initialPrompt: prompt,
        ),
      ),
    );
    await tester.pumpAndSettle();
    final first = worker.calls.first;
    expect(first['op'], 'send');
    expect(first['prompt'], prompt);
    expect(first.containsKey('directory'), isFalse);
  });

  testWidgets(
    'retry uses the same turn ID and exposes the recorded diagnostic',
    (tester) async {
      final worker = _Worker();
      await tester.pumpWidget(
        MaterialApp(
          home: ModelJobsScreen(
            jobs: worker,
            model: 'local',
            keep: '15m',
            budget: 8192,
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('New job'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), 'Check disk');
      await tester.tap(find.byTooltip('Run on PC'));
      await tester.pumpAndSettle();
      expect(find.textContaining('interrupted'), findsOneWidget);
      await tester.tap(find.byTooltip('Run on PC'));
      await tester.pumpAndSettle();
      final sends = worker.calls.where((r) => r['op'] == 'send').toList();
      expect(sends.length, 2);
      expect(sends.first, sends.last);
      expect(sends.last['ctx'], 8192);
      expect(sends.last.containsKey('messages'), isFalse);
      expect(find.text('Disk checked.'), findsOneWidget);
      await tester.tap(find.text('disk space'));
      await tester.pumpAndSettle();
      expect(find.textContaining('/tmp/example.log'), findsOneWidget);
    },
  );
}
