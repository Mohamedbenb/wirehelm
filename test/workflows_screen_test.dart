import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:remote_control/screens/workflows_screen.dart';
import 'package:remote_control/services/infrastructure.dart';

import 'infrastructure_test.dart' show FakeHost;

class _Host extends FakeHost {
  Report? plan;
  @override
  Future<Report> query(String action, [Report args = const {}]) async {
    calls.add(action);
    switch (action) {
      case 'report':
        return {'installed': true, 'version': 3};
      case 'workflowSave':
        plan = {...args, 'id': 1, 'revision': 1};
        return {};
      case 'workflowRun':
        expect(args, {'id': 1, 'revision': 1});
        return {
          'steps': [
            {'state': 'complete'},
          ],
        };
      case 'workflows':
        return {
          'active': true,
          'actions': {'summary': 'Record system health'},
          'conditions': {'always': 'Always'},
          'triggers': {'manual': 'Manual only'},
          'plans': [?plan],
          'history': [],
        };
    }
    throw StateError(action);
  }
}

void main() {
  testWidgets('build and run a named workflow on the selected PC', (
    tester,
  ) async {
    final api = _Host();
    addTearDown(api.session.dispose);
    await tester.pumpWidget(MaterialApp(home: WorkflowsScreen(api: api)));
    await tester.pumpAndSettle();
    Future<void> tap(String label) async {
      await tester.tap(find.text(label));
      await tester.pumpAndSettle();
    }

    await tap('New workflow');
    await tester.enterText(find.byType(TextField).first, 'Check PC');
    await tap('Add step');
    await tap('Record system health');
    await tester.ensureVisible(find.text('Save workflow'));
    await tap('Save workflow');
    expect(api.plan?['name'], 'Check PC');
    await tester.tap(find.byTooltip('Run now'));
    await tester.pumpAndSettle();
    expect(find.text('Run finished.'), findsOneWidget);
  });
}
