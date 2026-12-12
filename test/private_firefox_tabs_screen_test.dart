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

  List<Map<String, int>>? windows;
  List<Map<String, Object>>? regularWindows;
  final requests = <({String command, Map<String, dynamic> payload})>[];

  @override
  Future<Uint8List> run(
    String command, {
    Uint8List? input,
    Duration? timeout,
  }) async {
    final payload = jsonDecode(utf8.decode(input!)) as Map<String, dynamic>;
    if (payload['operation'] == 'windows') {
      expect(payload, {'operation': 'windows'});
      return utf8.encode(
        jsonEncode(
          windows == null
              ? {'status': 'reload_addon'}
              : {
                  'status': 'windows',
                  'windows': windows,
                  if (regularWindows != null) ...{
                    'regularWindows': regularWindows,
                    'protocol': {
                      'backupScopes': ['regular', 'private'],
                    },
                  },
                },
        ),
      );
    }
    requests.add((command: command, payload: payload));
    final reply = switch (payload['operation']) {
      'save'
          when payload['closeAfterSave'] == true &&
              payload['windowId'] == null =>
        {
          'status': 'choose_private_window',
          'windows': [
            {'id': 2, 'tabCount': 1},
            {'id': 7, 'tabCount': 9},
          ],
        },
      'save' when payload['closeAfterSave'] == true => {
        'status': 'already_saved',
        'closeStatus': 'closed',
      },
      'open_tab' => {'status': 'tab_opened'},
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
    'Send link targets the detected private window without a backup key',
    (tester) async {
      const device = Device(
        id: 'pc',
        name: 'PC',
        host: 'test',
        port: 22,
        username: 'test',
        commands: [],
      );
      final session = _Session()
        ..windows = [
          {'id': 7, 'tabCount': 2},
        ]
        ..regularWindows = [
          {'id': 8, 'tabCount': 4},
        ];
      await tester.pumpWidget(
        MaterialApp(
          home: PrivateFirefoxTabsScreen(device: device, session: session),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Firefox tabs'), findsOneWidget);
      expect(find.text('Regular window 1'), findsOneWidget);
      expect(find.text('4 tabs'), findsOneWidget);
      expect(find.text('Window 1 · 2 tabs'), findsOneWidget);
      await tester.tap(find.text('Send link'));
      await tester.pumpAndSettle();
      final url =
          'https://example.test/search?q=%41%20test&token=${'a' * 5000}';
      await tester.enterText(
        find.byType(TextField),
        ' https://example.test/search?q=%41 test&token=${'a' * 5000} ',
      );
      await tester.tap(find.text('Send'));
      await tester.pumpAndSettle();
      expect(session.requests.single.payload, {
        'operation': 'open_tab',
        'url': url,
        'windowId': 7,
        'expectedCount': 2,
      });
      expect(session.requests.single.command, isNot(contains(url)));
      expect(
        find.text('Link opened in private Firefox on the PC.'),
        findsOneWidget,
      );
    },
  );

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

      await tester.pumpAndSettle();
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
        'chooseWindow': true,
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

      await tester.tap(find.text('Save private window'));
      await tester.pumpAndSettle();
      final close = find.widgetWithText(
        CheckboxListTile,
        'Close private window after saving',
      );
      expect(tester.widget<CheckboxListTile>(close).value, isFalse);
      await tester.tap(close);
      await tester.tap(find.text('Save'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      final readsAfterChoosing = reads;
      expect(find.text('Window 1 · 1 tab'), findsOneWidget);
      await tester.tap(find.text('Window 2 · 9 tabs'));
      await tester.pumpAndSettle();
      expect(session.requests.last.payload['closeAfterSave'], isTrue);
      expect(session.requests.last.payload['windowId'], 7);
      expect(reads, readsAfterChoosing);
      expect(
        find.text(
          'These tabs already have a saved backup. The private window was closed.',
        ),
        findsOneWidget,
      );

      session.windows = [];
      Future<void> refresh() async {
        await tester.tap(find.byTooltip('Refresh windows'));
        await tester.pumpAndSettle();
      }

      await refresh();
      expect(find.text('No private windows open'), findsOneWidget);
      session.windows = [
        {'id': 2, 'tabCount': 1},
      ];
      await refresh();
      expect(find.text('1 private window open'), findsOneWidget);
      session.windows!.add({'id': 7, 'tabCount': 9});
      await refresh();
      expect(find.text('2 private windows open'), findsOneWidget);
      await tester.tap(find.text('Window 2 · 9 tabs'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();
      expect(session.requests.last.payload['windowId'], 7);
      expect(session.requests.last.payload['expectedCount'], 9);
      session.regularWindows = [
        {'id': 12, 'tabCount': 1, 'title': 'Synthetic regular title'},
      ];
      await refresh();
      await tester.tap(find.text('Synthetic regular title'));
      await tester.pumpAndSettle();
      expect(find.text('Save regular window'), findsOneWidget);
      expect(find.byType(CheckboxListTile), findsNothing);
      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();
      expect(session.requests.last.payload, {
        'operation': 'save_regular',
        'name': '',
        'password': stored,
        'windowId': 12,
        'expectedCount': 1,
      });
    },
  );
}
