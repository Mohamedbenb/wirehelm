import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:remote_control/models/device.dart';
import 'package:remote_control/screens/infrastructure_screen.dart';
import 'package:remote_control/services/infrastructure.dart';
import 'package:remote_control/ssh/ssh_session.dart';

class FakeHost extends Infrastructure {
  FakeHost()
    : super(
        const Device(
          id: '1',
          name: 'PC',
          host: 'localhost',
          port: 22,
          username: 'user',
          commands: [],
        ),
        SshSession(manageBackgroundKeepAlive: false),
      );
  final calls = <String>[];
  @override
  Future<int?> latency() async => 3;
  @override
  Future<Report> query(String action, [Report args = const {}]) async {
    calls.add(action);
    if (action == 'processes') {
      return {
        'rows': [
          {'pid': 5, 'cpu': 3, 'name': 'demo', 'mib': 14},
        ],
      };
    }
    return {
      'version': 2,
      'active': true,
      'now': 1000,
      'journalAccess': true,
      'events': [],
      'trend': [
        [990, 15, 95, null],
      ],
      'config': {
        'interval': 30,
        'days': 7,
        'ram': 90,
        'disk': 90,
        'temperature': 90,
      },
      'sample': {
        't': 990,
        'cpu': 15,
        'ram': 95,
        'available': 700,
        'disk': 33,
        'free': 50,
        'swap': 0,
        'swapTotal': 0,
        'uptime': 120,
      },
    };
  }
}

void main() {
  test('service actions use a restricted command and unit', () {
    expect(serviceCommand('sshd.service', 'restart'), contains('restart --'));
    for (final name in [
      '-a.service',
      'bad;echo.service',
      'x.socket',
      'a/b.service',
    ]) {
      expect(() => serviceCommand(name, 'start'), throwsArgumentError);
    }
    expect(() => serviceCommand('sshd.service', 'enable'), throwsArgumentError);
  });
  testWidgets('dashboard shows pressure and loads processes only on demand', (
    tester,
  ) async {
    final api = FakeHost();
    await tester.pumpWidget(MaterialApp(home: InfrastructureScreen(api: api)));
    await tester.pumpAndSettle();
    expect(find.text('High memory use'), findsOneWidget);
    expect(api.calls, ['report']);
    await tester.tap(find.text('Processes'));
    await tester.pumpAndSettle();
    expect(find.text('demo'), findsOneWidget);
    expect(api.calls, ['report', 'processes']);
  });
  testWidgets('settings can be dismissed without modifying the service', (
    tester,
  ) async {
    final api = FakeHost();
    await tester.pumpWidget(MaterialApp(home: InfrastructureScreen(api: api)));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Recording settings'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(api.calls, ['report']);
  });
}
