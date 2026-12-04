import 'dart:convert';

import 'package:dartssh2/dartssh2.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:remote_control/models/device.dart';
import 'package:remote_control/screens/private_firefox_tabs_screen.dart';
import 'package:remote_control/ssh/ssh_session.dart';

class _Client extends Fake implements SSHClient {}

class _Session extends Fake implements SshSession {
  @override
  final client = _Client();
  @override
  String get deviceId => 'pc';
  @override
  bool get isConnected => true;
  @override
  String get hostKeyIdentity => 'synthetic-host-key';
  @override
  String get authenticatedUsername => 'test';

  final requests = <({String command, Map<String, dynamic> payload})>[];

  @override
  Future<Uint8List> run(
    String command, {
    Uint8List? input,
    Duration? timeout,
  }) async {
    final payload = jsonDecode(utf8.decode(input!)) as Map<String, dynamic>;
    requests.add((command: command, payload: payload));
    final reply = switch (payload['operation']) {
      'restore' => {'status': 'restored'},
      'delete' => {'status': 'deleted', 'sessions': []},
      'rename' => {
        'status': 'renamed',
        'sessions': [
          {'id': 'older', 'name': payload['name'], 'savedAt': 1700000000},
        ],
      },
      _ => {
        'status': payload['operation'] == 'save' ? 'saved' : 'listed',
        'sessions': [
          {'id': 'older', 'name': 'Dummy backup', 'savedAt': 1700000000},
        ],
      },
    };
    return Uint8List.fromList(utf8.encode(jsonEncode(reply)));
  }
}

void main() {
  testWidgets(
    'private Firefox backup uses one phone key and requires biometric access',
    (tester) async {
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      const auth = MethodChannel('remote_control/desktop_unlock');
      const vault = MethodChannel(
        'plugins.it_nomads.com/flutter_secure_storage',
      );
      String? stored;
      var rejectRead = false;
      var reads = 0;
      messenger.setMockMethodCallHandler(auth, (_) async => true);
      messenger.setMockMethodCallHandler(vault, (call) async {
        final args = call.arguments as Map;
        final options = args['options'] as Map;
        expect(
          options['storageNamespace'],
          startsWith('wirehelm_firefox_tabs_v1_'),
        );
        expect(options['requireBiometricsPerOperation'], 'true');
        switch (call.method) {
          case 'containsKey':
            return stored != null;
          case 'write':
            stored = args['value'] as String;
            return null;
          case 'read':
            reads++;
            if (rejectRead) throw PlatformException(code: 'cancelled');
            return stored;
          default:
            throw MissingPluginException(call.method);
        }
      });
      addTearDown(() {
        messenger.setMockMethodCallHandler(auth, null);
        messenger.setMockMethodCallHandler(vault, null);
      });
      const device = Device(
        id: 'pc',
        name: 'PC',
        host: 'test',
        port: 22,
        username: 'test',
        commands: [],
      );
      final session = _Session();
      await tester.pumpWidget(
        MaterialApp(
          home: PrivateFirefoxTabsScreen(device: device, session: session),
        ),
      );

      await tester.tap(find.text('View saved sessions'));
      await tester.pumpAndSettle();
      expect(
        find.text('This phone has no key for that backup.'),
        findsOneWidget,
      );
      expect(session.requests, isEmpty);

      await tester.tap(find.text('Save private window'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), 'Dummy backup');
      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();
      expect(find.byType(TextField), findsNothing);
      expect(base64Decode(stored!), hasLength(32));
      expect(session.requests.single.command, contains('sessions'));
      expect(session.requests.single.command, isNot(contains(stored!)));
      expect(session.requests.single.payload, {
        'operation': 'save',
        'name': 'Dummy backup',
        'password': stored,
      });
      expect(reads, 0);

      rejectRead = true;
      Future<void> choose(String action) async {
        await tester.tap(find.byTooltip('Backup actions'));
        await tester.pumpAndSettle();
        await tester.tap(find.text(action));
        await tester.pumpAndSettle();
      }

      await choose('Restore');
      await tester.pumpAndSettle();
      expect(find.text('Biometric approval did not complete.'), findsOneWidget);
      expect(session.requests, hasLength(1));
      rejectRead = false;

      await choose('Restore');
      expect(reads, 2);
      expect(session.requests.last.payload, {
        'operation': 'restore',
        'id': 'older',
        'password': stored,
      });

      await choose('Rename');
      await tester.enterText(find.byType(TextField), 'Renamed dummy');
      await tester.tap(find.widgetWithText(FilledButton, 'Rename'));
      await tester.pumpAndSettle();
      expect(session.requests.last.payload, {
        'operation': 'rename',
        'id': 'older',
        'name': 'Renamed dummy',
        'password': stored,
      });
      expect(find.text('Renamed dummy'), findsOneWidget);

      await choose('Delete');
      expect(find.text('Delete backup?'), findsOneWidget);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(session.requests, hasLength(3));
      await choose('Delete');
      await tester.tap(find.text('Delete'));
      await tester.pumpAndSettle();
      expect(session.requests.last.payload['operation'], 'delete');
      expect(find.text('No saved sessions yet.'), findsOneWidget);
    },
  );
}
