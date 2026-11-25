import 'dart:async';
import 'dart:convert';

import 'package:dartssh2/dartssh2.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:remote_control/models/device.dart';
import 'package:remote_control/screens/remote_desktop_screen.dart';
import 'package:remote_control/ssh/ssh_session.dart';

class _Channel extends Fake implements SSHSession {
  final output = StreamController<Uint8List>();
  final input = StreamController<Uint8List>();
  @override
  Stream<Uint8List> get stdout => output.stream;
  @override
  Stream<Uint8List> get stderr => const Stream.empty();
  @override
  StreamSink<Uint8List> get stdin => input.sink;
  @override
  void close() {
    output.close();
  }

  @override
  void kill(SSHSignal signal) {}
}

class _Client extends Fake implements SSHClient {
  final commands = <String>[];
  final channels = <_Channel>[];
  @override
  Future<SSHSession> execute(
    String command, {
    SSHPtyConfig? pty,
    SSHX11Config? x11,
    Map<String, String>? environment,
  }) async {
    commands.add(command);
    final channel = _Channel();
    channels.add(channel);
    if (command.contains('__NC_INPUT_READY__')) {
      channel.output.add(utf8.encode('__NC_INPUT_READY__'));
    } else {
      // A synthetic 16 × 10 JPEG. No desktop input or capture is required.
      channel.output.add(
        base64Decode(
          '/9j/4AAQSkZJRgABAgAAAQABAAD//gAPTGF2YzYzLjEuMTAyAP/bAEMACAQEBAQEBQUFBQUFBgYGBgYGBgYGBgYGBgcHBwgICAcHBwYGBwcICAgICQkJCAgICAkJCgoKDAwLCw4ODhERFP/EAEsAAQEAAAAAAAAAAAAAAAAAAAAIAQEAAAAAAAAAAAAAAAAAAAAAEAEAAAAAAAAAAAAAAAAAAAAAEQEAAAAAAAAAAAAAAAAAAAAA/8AAEQgACgAQAwEiAAIRAAMRAP/aAAwDAQACEQMRAD8An8AH/9k=',
        ),
      );
    }
    return channel;
  }
}

class _Session extends Fake implements SshSession {
  @override
  final _Client client = _Client();
  @override
  String get deviceId => 'pc';
  @override
  bool get isConnected => true;
  @override
  Future<Uint8List> run(
    String command, {
    Uint8List? input,
    Duration? timeout,
  }) async => utf8.encode('__WH_X11__');
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          SystemChannels.platform,
          (call) async => null,
        );
  });
  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, null);
  });
  const device = Device(
    id: 'pc',
    name: 'PC',
    host: 'example.test',
    port: 22,
    username: 'test',
    shellStyle: 'linux',
    commands: [],
  );

  testWidgets(
    'Android overlays retain capture and fullscreen tools are outside the image',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      final session = _Session();
      await tester.binding.setSurfaceSize(const Size(800, 450));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpWidget(
        MaterialApp(
          home: RemoteDesktopScreen(device: device, session: session),
        ),
      );
      await tester.tap(find.text('Start live view'));
      await tester.pump();
      for (var i = 0; i < 30 && find.byType(RawImage).evaluate().isEmpty; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
        await tester.pump();
      }
      expect(find.byType(RawImage), findsOneWidget);
      expect(session.client.commands.last, contains('framerate 24'));
      expect(session.client.commands.last, contains('min(1920,iw)'));
      await tester.tap(find.byTooltip('Full screen · landscape'));
      await tester.pumpAndSettle();
      final image = tester.getRect(find.byType(RawImage));
      for (final name in [
        'Exit full screen',
        'Live desktop options',
        'Type text',
        'Left click',
        'Right click',
        'Stop live desktop',
      ]) {
        expect(find.byTooltip(name), findsOneWidget, reason: name);
        expect(
          image.overlaps(tester.getRect(find.byTooltip(name))),
          isFalse,
          reason: name,
        );
      }
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      await tester.pump(const Duration(seconds: 12));
      expect(session.client.channels.last.output.isClosed, isFalse);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      await tester.pump(const Duration(seconds: 1));
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump(const Duration(seconds: 5));
      expect(find.byTooltip('Exit full screen'), findsOneWidget);
      expect(session.client.commands, hasLength(2));
      expect(session.client.channels.last.output.isClosed, isFalse);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      await tester.pump(const Duration(seconds: 5));
      await tester.pump();
      expect(session.client.channels.last.output.isClosed, isTrue);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets('options can be saved for a device before starting capture', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    final session = _Session();
    await tester.pumpWidget(
      MaterialApp(
        home: RemoteDesktopScreen(device: device, session: session),
      ),
    );
    await tester.tap(find.byTooltip('Live desktop options'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('1920 px'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('1280 px').last);
    await tester.pumpAndSettle();
    await tester.tap(find.text('24 fps'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('15 fps').last);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getStringList('desktop_view_v1_pc'), [
      'balanced',
      'standard',
      'pointer',
      'high',
    ]);
    expect(session.client.commands, isEmpty);
  });

  testWidgets(
    'resolution and frame rate are restored before automatic startup',
    (tester) async {
      SharedPreferences.setMockInitialValues({
        'desktop_view_v1_pc': <String>['quadHd', 'smooth', 'touch', 'medium'],
      });
      final session = _Session();
      await tester.pumpWidget(
        MaterialApp(
          home: RemoteDesktopScreen(
            device: device,
            session: session,
            startOnOpen: true,
          ),
        ),
      );
      await tester.pump();
      expect(session.client.commands.last, contains('min(2560,iw)'));
      expect(session.client.commands.last, contains('framerate 30'));
      await tester.pumpWidget(const SizedBox());
      await tester.pump();
    },
  );
}
