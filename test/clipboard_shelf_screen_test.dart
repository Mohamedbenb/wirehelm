import 'dart:async';
import 'dart:convert';

import 'package:dartssh2/dartssh2.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:remote_control/customization/local_customization.dart';
import 'package:remote_control/screens/pc_clipboard_screen.dart';
import 'package:remote_control/models/device.dart';
import 'package:remote_control/screens/clipboard_shelf_screen.dart';
import 'package:remote_control/services/device_storage.dart';
import 'package:remote_control/ssh/ssh_session.dart';

const _pc = Device(
  id: 'shelf-pc',
  name: 'Saved PC',
  host: 'pc.test',
  port: 22,
  username: 'owner',
  shellStyle: 'linux',
  commands: [],
);

class _Client extends Fake implements SSHClient {
  @override
  bool get isClosed => false;
}

class _ConnectedShelfSession extends Fake implements SshSession {
  @override
  final SSHClient client = _Client();
  @override
  bool get isConnected => true;
  @override
  String get deviceId => _pc.id;
  @override
  String get configuredEndpoint => '${_pc.host}:${_pc.port}';
  @override
  String get authenticatedUsername => _pc.username;
  @override
  String get hostKeyIdentity => 'verified';

  var reads = 0;
  static final textId = '1' * 64;
  static final imageId = '2' * 64;

  @override
  Future<Uint8List> run(
    String command, {
    Uint8List? input,
    Duration? timeout,
  }) async {
    reads++;
    if (command.endsWith("'$textId'")) {
      return utf8.encode(jsonEncode({'text': 'Complete remote note'}));
    }
    return utf8.encode(
      jsonEncode({
        'entries': [
          {'id': textId, 'preview': 'Remote note', 'kind': 'text'},
          {'id': imageId, 'preview': '▨ 200x100', 'kind': 'image'},
        ],
      }),
    );
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final calls = <Map<dynamic, dynamic>>[];
  var enabled = false;
  var screenshots = true;
  setUp(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('remote_control/clipboard_shelf_events'),
          (_) async => null,
        );
    calls.clear();
    enabled = false;
    screenshots = true;
    SharedPreferences.setMockInitialValues({});
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(LocalCustomization.channel, (call) async {
          final args = Map<dynamic, dynamic>.from(call.arguments as Map? ?? {});
          calls.add({...args, 'method': call.method});
          if (args['op'] == 'detail') {
            return jsonEncode({
              'kind': 'text',
              'text': 'Complete clipboard text',
            });
          }
          if (args['op'] == 'configure') {
            enabled = jsonDecode(args['config'] as String)['enabled'] == true;
            screenshots =
                jsonDecode(args['config'] as String)['screenshots'] != false;
          }
          return jsonEncode({
            'policy': {
              'enabled': enabled,
              'limit': 100,
              'days': 7,
              'images': true,
              'screenshots': screenshots,
              'excluded': [],
            },
            'observerAt': 1,
            'observerVersion': 195,
            'entries': [
              {
                'id': 1,
                'kind': 'text',
                'text': 'Sample shelf text',
                'source': 'com.example.app',
                'app': 'Example',
                'at': 1794560000000,
                'pinned': true,
              },
            ],
          });
        });
  });
  tearDown(
    () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(LocalCustomization.channel, null),
  );
  testWidgets('PC history lists all returned entries and opens text by ID', (
    t,
  ) async {
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    final session = _ConnectedShelfSession();
    await t.pumpWidget(
      MaterialApp(
        home: PcClipboardScreen(device: _pc, session: session),
      ),
    );
    await t.pumpAndSettle();
    expect(session.reads, 1);
    expect(find.text('Remote note'), findsOneWidget);
    expect(find.text('▨ 200x100'), findsOneWidget);
    expect(find.byTooltip('Copy to phone'), findsOneWidget);
    await t.tap(find.text('Remote note'));
    await t.pumpAndSettle();
    expect(find.text('Complete remote note'), findsOneWidget);
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    await t.pump();
    await t.pump(const Duration(seconds: 12));
    expect(session.reads, 2);
    expect(find.text('Complete remote note'), findsNothing);
    await t.pumpWidget(const SizedBox());
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
  });
  testWidgets('capture is explicit and saved clips can be copied', (t) async {
    await t.pumpWidget(const MaterialApp(home: ClipboardShelfScreen()));
    await t.pumpAndSettle();
    expect(find.text('Save copied items'), findsOneWidget);
    expect(enabled, false);
    await t.tap(find.byType(SwitchListTile).first);
    await t.pumpAndSettle();
    expect(enabled, true);
    await t.ensureVisible(find.text('Sample shelf text'));
    await t.tap(find.text('Sample shelf text'));
    await t.pumpAndSettle();
    expect(calls.any((c) => c['op'] == 'copy' && c['id'] == 1), true);
  });
  testWidgets(
    'search reaches native full-text lookup and clearing preserves pins by default',
    (t) async {
      await t.pumpWidget(const MaterialApp(home: ClipboardShelfScreen()));
      await t.pumpAndSettle();
      final search = find.byType(TextField).first;
      await t.ensureVisible(search);
      await t.enterText(search, 'needle');
      await t.pump(const Duration(milliseconds: 350));
      await t.pumpAndSettle();
      expect(calls.last['query'], 'needle');
      await t.tap(find.byTooltip('Clear history'));
      await t.pumpAndSettle();
      expect(find.text('Include pinned clips'), findsOneWidget);
      await t.tap(find.widgetWithText(FilledButton, 'Clear history'));
      await t.pumpAndSettle();
      expect(calls.last['op'], 'clear');
      expect(calls.last['includePins'], false);
    },
  );
  testWidgets('automatic screenshots can be disabled independently', (t) async {
    await t.pumpWidget(const MaterialApp(home: ClipboardShelfScreen()));
    await t.pumpAndSettle();
    await t.tap(find.text('History and privacy'));
    await t.pumpAndSettle();
    await t.ensureVisible(find.text('Automatically copy screenshots'));
    await t.tap(find.text('Automatically copy screenshots'));
    await t.pumpAndSettle();
    expect(screenshots, false);
  });
  testWidgets('PC sending requires a selected target before reading a clip', (
    t,
  ) async {
    await t.pumpWidget(const MaterialApp(home: ClipboardShelfScreen()));
    await t.pumpAndSettle();
    await t.ensureVisible(find.text('Send to PC'));
    await t.tap(find.text('Send to PC'));
    await t.pump();
    await t.pump(const Duration(milliseconds: 500));
    expect(find.text('Send to PC clipboard'), findsOneWidget);
    expect(
      find.text('No saved computers. Add one in Devices.'),
      findsOneWidget,
    );
    expect(calls.any((c) => c['op'] == 'detail'), false);
    final c = t.element(find.text('Send to PC clipboard'));
    Navigator.of(c).pop();
    await t.pumpAndSettle();
  });
  testWidgets(
    'a disconnected saved PC is selectable and receives the clip after connecting',
    (t) async {
      await DeviceStorage().saveDevices([_pc]);
      final connection = Completer<SshSession>();
      final active = _ConnectedShelfSession();
      var attempts = 0;
      var sends = 0;
      await t.pumpWidget(
        MaterialApp(
          home: ClipboardShelfScreen(
            connectPc: (device, {required verifyHostKey}) {
              expect(device.id, _pc.id);
              attempts++;
              return connection.future;
            },
            sendClip:
                (
                  device,
                  session,
                  payload, {
                  required image,
                  required mime,
                }) async {
                  expect(device.id, _pc.id);
                  expect(session, same(active));
                  expect(utf8.decode(payload), 'Complete clipboard text');
                  expect(image, isFalse);
                  sends++;
                },
          ),
        ),
      );
      await t.pumpAndSettle();
      await t.ensureVisible(find.text('Send to PC'));
      await t.tap(find.text('Send to PC'));
      await t.pump();
      await t.pump(const Duration(milliseconds: 500));
      expect(find.text('Tap to connect and send'), findsOneWidget);
      expect(
        t.widget<ListTile>(find.widgetWithText(ListTile, _pc.name)).enabled,
        isTrue,
      );
      await t.tap(find.text(_pc.name));
      await t.pump();
      await t.pump(const Duration(milliseconds: 500));
      expect(attempts, 1);
      expect(calls.any((c) => c['op'] == 'detail'), isFalse);
      expect(sends, 0);
      connection.complete(active);
      await t.pumpAndSettle();
      expect(calls.where((c) => c['op'] == 'detail').single['id'], 1);
      expect(sends, 1);
      expect(find.text('Copied to Saved PC’s clipboard.'), findsOneWidget);
    },
  );
  testWidgets('shelf menu offers explicit Edge panel quick add', (t) async {
    await t.pumpWidget(const MaterialApp(home: ClipboardShelfScreen()));
    await t.pumpAndSettle();
    await t.tap(find.byTooltip('Shelf options'));
    await t.pumpAndSettle();
    await t.tap(find.text('Add to Edge panel'));
    await t.pumpAndSettle();
    expect(calls.any((c) => c['method'] == 'addClipboardEdgeShortcut'), true);
  });
}
