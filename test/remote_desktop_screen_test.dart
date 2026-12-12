import 'dart:async';
import 'dart:convert';

import 'package:dartssh2/dartssh2.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:remote_control/models/device.dart';
import 'package:remote_control/screens/administrator_prompt_screen.dart';
import 'package:remote_control/screens/remote_desktop_screen.dart';
import 'package:remote_control/screens/remote_keyboard_screen.dart';
import 'package:remote_control/ssh/ssh_session.dart';

class _Channel extends Fake implements SSHSession {
  final output = StreamController<Uint8List>();
  final input = StreamController<Uint8List>();
  final errors = StreamController<Uint8List>();
  @override
  Stream<Uint8List> get stdout => output.stream;
  @override
  Stream<Uint8List> get stderr => errors.stream;
  @override
  StreamSink<Uint8List> get stdin => input.sink;
  @override
  void close() {
    output.close();
    errors.close();
  }

  @override
  void kill(SSHSignal signal) {}
}

class _Client extends Fake implements SSHClient {
  final bool wayland;
  final commands = <String>[];
  final channels = <_Channel>[];
  final inputs = <Map<String, dynamic>>[];
  bool administratorPromptFocused = true;
  bool failCapture = false;

  _Client(this.wayland);
  @override
  Future<SSHSession> execute(
    String command, {
    SSHPtyConfig? pty,
    SSHX11Config? x11,
    Map<String, String>? environment,
  }) async {
    commands.add(command);
    if (failCapture && !command.contains('__NC_INPUT_READY__')) {
      throw StateError('Synthetic capture startup failure.');
    }
    final channel = _Channel();
    channels.add(channel);
    if (wayland) {
      channel.input.stream.listen((line) {
        final event = jsonDecode(utf8.decode(line)) as Map<String, dynamic>;
        inputs.add(event);
        final response = event.containsKey('remember')
            ? {'ready': true}
            : event['verifyAdministratorPrompt'] == true &&
                  !administratorPromptFocused
            ? {'error': 'No KDE administrator prompt is focused on the PC.'}
            : {'ok': true};
        channel.output.add(utf8.encode('${jsonEncode(response)}\n'));
      });
      return channel;
    }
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
  final bool wayland;
  @override
  String? hostKeyIdentity;

  _Session({this.wayland = false, this.hostKeyIdentity});

  @override
  late final _Client client = _Client(wayland);
  @override
  String get deviceId => 'pc';
  @override
  bool isConnected = true;
  @override
  String? get authenticatedUsername => 'test';
  @override
  Future<Uint8List> run(
    String command, {
    Uint8List? input,
    Duration? timeout,
  }) async => utf8.encode(wayland ? '__WH_WAYLAND__' : '__WH_X11__');
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() {
    rootBundle.evict('assets/desktop/wayland.py');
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
    'capture failure shows its stage and opens the same PC keyboard',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      final session = _Session();
      session.client.failCapture = true;
      await tester.pumpWidget(
        MaterialApp(
          home: RemoteDesktopScreen(device: device, session: session),
        ),
      );
      await tester.tap(find.text('Start live view'));
      await tester.pumpAndSettle();
      expect(find.text('Stopped at · Start screen capture'), findsOneWidget);
      expect(find.text('Synthetic capture startup failure.'), findsOneWidget);
      expect(
        tester
            .widget<OutlinedButton>(
              find.widgetWithText(OutlinedButton, 'Terminal'),
            )
            .onPressed,
        isNotNull,
      );
      await tester.tap(find.text('Remote keyboard'));
      await tester.pumpAndSettle();
      final keyboard = tester.widget<RemoteKeyboardScreen>(
        find.byType(RemoteKeyboardScreen),
      );
      expect(keyboard.session, same(session));
      expect(keyboard.device.id, device.id);
      await tester.pageBack();
      await tester.pumpAndSettle();
      expect(find.text('Retry'), findsOneWidget);
    },
  );

  testWidgets('recovery retry reconnects a disconnected SSH session', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    final session = _Session()..isConnected = false;
    var reconnects = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: RemoteDesktopScreen(
          device: device,
          session: session,
          onReconnect: () async {
            reconnects++;
            session.isConnected = true;
            session.client.failCapture = true;
          },
        ),
      ),
    );
    await tester.tap(find.text('Start live view'));
    await tester.pumpAndSettle();
    expect(find.text('Stopped at · Connect over SSH'), findsOneWidget);
    expect(
      tester
          .widget<OutlinedButton>(
            find.widgetWithText(OutlinedButton, 'Terminal'),
          )
          .onPressed,
      isNull,
    );
    await tester.tap(find.text('Retry'));
    await tester.pumpAndSettle();
    expect(reconnects, 1);
    expect(find.text('Stopped at · Start screen capture'), findsOneWidget);
  });

  testWidgets('administrator tool adds its own device to Edge controls', (
    tester,
  ) async {
    const customization = MethodChannel('remote_control/customization');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(customization, (call) async {
      if (call.method == 'edgeActions') return '{"raw":"{}"}';
      expect(call.method, 'setEdgeControlVisibility');
      expect(call.arguments, {
        'control': 'administrator',
        'device': 'pc',
        'shown': true,
      });
      return jsonEncode({
        'raw': jsonEncode({
          'controls': ['bulb', 'power', 'text', 'administrator'],
          'administratorDevice': 'pc',
        }),
      });
    });
    addTearDown(() => messenger.setMockMethodCallHandler(customization, null));
    await tester.pumpWidget(
      MaterialApp(
        home: AdministratorPromptScreen(device: device, session: _Session()),
      ),
    );
    await tester.pumpAndSettle();
    final toggle = find.widgetWithText(SwitchListTile, 'Show in Edge panel');
    expect(tester.widget<SwitchListTile>(toggle).value, isFalse);
    await tester.tap(toggle);
    await tester.pumpAndSettle();
    expect(tester.widget<SwitchListTile>(toggle).value, isTrue);
  });

  testWidgets('administrator password submits via keyboard only when focused', (
    tester,
  ) async {
    final session = _Session(wayland: true, hostKeyIdentity: 'test-key');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    const desktopUnlock = MethodChannel('remote_control/desktop_unlock');
    const vault = MethodChannel('plugins.it_nomads.com/flutter_secure_storage');
    messenger.setMockMethodCallHandler(desktopUnlock, (_) async => false);
    messenger.setMockMethodCallHandler(vault, (_) async => null);
    addTearDown(() {
      messenger.setMockMethodCallHandler(desktopUnlock, null);
      messenger.setMockMethodCallHandler(vault, null);
    });
    await tester.pumpWidget(
      MaterialApp(
        home: AdministratorPromptScreen(device: device, session: session),
      ),
    );
    await tester.pumpAndSettle();
    final field = tester.widget<TextField>(find.byType(TextField));
    expect(field.obscureText, isTrue);
    expect(field.enableIMEPersonalizedLearning, isFalse);
    expect(find.text('Set biometric password'), findsNothing);
    await tester.enterText(find.byType(TextField), 'Example+9');
    await tester.tap(find.byTooltip('Show password'));
    await tester.pump();
    final visibleField = tester.widget<TextField>(find.byType(TextField));
    expect(visibleField.obscureText, isFalse);
    expect(visibleField.controller!.text, 'Example+9');
    expect(visibleField.enableIMEPersonalizedLearning, isFalse);
    await tester.tap(find.byTooltip('Hide password'));
    await tester.pump();
    expect(
      tester.widget<TextField>(find.byType(TextField)).obscureText,
      isTrue,
    );
    session.client.administratorPromptFocused = false;
    await tester.testTextInput.receiveAction(TextInputAction.done);
    for (var i = 0; i < 30 && session.client.inputs.length < 2; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await tester.pump();
    }
    await tester.pumpAndSettle();
    expect(
      find.text('No KDE administrator prompt is focused on the PC.'),
      findsOneWidget,
    );
    expect(session.client.inputs, [
      {'remember': false, 'restoreToken': null},
      {'verifyAdministratorPrompt': true},
    ]);
    session.client.administratorPromptFocused = true;
    await tester.tap(find.widgetWithText(FilledButton, 'Verify prompt'));
    await tester.pumpAndSettle();
    expect(session.client.inputs.last, {'administratorPassword': 'Example+9'});
    expect(session.client.commands, everyElement(contains('keyboard')));
    expect(find.byType(RawImage), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('configured password is read only after a successful focus check', (
    tester,
  ) async {
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    const desktopUnlock = MethodChannel('remote_control/desktop_unlock');
    const vault = MethodChannel('plugins.it_nomads.com/flutter_secure_storage');
    final saved = <String, String>{};
    var cancelBiometrics = false;
    var reads = 0;
    messenger.setMockMethodCallHandler(desktopUnlock, (_) async => true);
    messenger.setMockMethodCallHandler(vault, (call) async {
      final args = call.arguments as Map;
      final key = args['key'] as String;
      if (key.startsWith('wayland_') && call.method == 'read') return null;
      final options = args['options'] as Map;
      expect(options['enforceBiometrics'], 'true');
      expect(options['requireBiometricsPerOperation'], 'true');
      switch (call.method) {
        case 'containsKey':
          return saved.containsKey(key);
        case 'write':
          saved[key] = args['value'] as String;
        case 'read':
          reads++;
          if (cancelBiometrics) throw PlatformException(code: 'cancelled');
          return saved[key];
        default:
          throw MissingPluginException(call.method);
      }
      return null;
    });
    addTearDown(() {
      messenger.setMockMethodCallHandler(desktopUnlock, null);
      messenger.setMockMethodCallHandler(vault, null);
    });
    final session = _Session(wayland: true, hostKeyIdentity: 'test-key');
    await tester.pumpWidget(
      MaterialApp(
        home: AdministratorPromptScreen(device: device, session: session),
      ),
    );
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'Example+9');
    await tester.pump();
    await tester.tap(find.text('Set biometric password'));
    await tester.pumpAndSettle();
    expect(saved.values, ['Example+9']);
    expect(session.client.inputs, isEmpty);
    expect(reads, 0);

    final verify = find.text('Verify with biometrics');
    cancelBiometrics = true;
    await tester.tap(verify);
    for (var i = 0; i < 30 && reads == 0; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await tester.pump();
    }
    await tester.pumpAndSettle();
    expect(reads, 1);
    expect(session.client.inputs.last, {'verifyAdministratorPrompt': true});
    cancelBiometrics = false;
    await tester.tap(verify);
    await tester.pumpAndSettle();
    expect(reads, 2);
    expect(session.client.inputs.last, {'administratorPassword': 'Example+9'});
    session.client.administratorPromptFocused = false;
    await tester.tap(verify);
    await tester.pump();
    for (
      var i = 0;
      i < 30 && find.byType(LinearProgressIndicator).evaluate().isNotEmpty;
      i++
    ) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await tester.pump();
    }
    expect(
      find.text('No KDE administrator prompt is focused on the PC.'),
      findsOneWidget,
      reason:
          'Input events: ${session.client.inputs.map((input) => input.keys).toList()}',
    );
    await tester.pumpAndSettle();
    expect(reads, 2);
    expect(session.client.inputs.last, {'verifyAdministratorPrompt': true});
    await tester.pumpWidget(const SizedBox());
  });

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
