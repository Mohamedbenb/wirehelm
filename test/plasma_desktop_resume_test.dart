import 'dart:convert';

import 'package:dartssh2/dartssh2.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:remote_control/models/device.dart';
import 'package:remote_control/screens/controls_screen.dart';
import 'package:remote_control/services/plasma_desktop_resume.dart';
import 'package:remote_control/services/plasma_power.dart';
import 'package:remote_control/ssh/ssh_session.dart';

const _pc = Device(
  id: 'pc',
  name: 'Desktop',
  host: 'desktop',
  port: 22,
  username: 'owner',
  shellStyle: 'linux',
  desktopProfile: 'cachyos',
  commands: [],
);

class _Client implements SSHClient {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _DesktopSession extends SshSession {
  _DesktopSession(this.replies) : super(manageBackgroundKeepAlive: false);

  final List<String> replies;
  final commands = <String>[];
  final greeterRequests = <Map<String, dynamic>>[];
  final sudoCommands = <String>[];
  void Function(String)? onReply;

  @override
  SSHClient? client = _Client();

  @override
  bool get isConnected => true;

  @override
  String get deviceId => _pc.id;

  @override
  String? hostKeyIdentity = 'verified';

  @override
  String get authenticatedUsername => _pc.username;

  @override
  Future<Uint8List> run(
    String command, {
    Uint8List? input,
    Duration? timeout,
  }) async {
    commands.add(command);
    final reply = replies.removeAt(0);
    onReply?.call(reply);
    if (command.startsWith('sh -c') &&
        command.contains('WIREHELM_POWER_ACCEPTED')) {
      return utf8.encode(reply);
    }
    expect(input, isNotNull);
    if (command.contains('wirehelm-plasma-sign-in')) {
      greeterRequests.add(
        jsonDecode(utf8.decode(input!)) as Map<String, dynamic>,
      );
      return utf8.encode('$reply\n');
    }
    return utf8.encode('__WIREHELM_PLASMA__ $reply\n');
  }

  @override
  Future<Uint8List> runSudoCommand(
    String command, {
    required String password,
  }) async {
    expect(password, 'synthetic-password');
    sudoCommands.add(command);
    return utf8.encode('__WIREHELM_POWER_ACCEPTED__');
  }
}

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('remote_control/desktop_unlock');
  const vault = MethodChannel('plugins.it_nomads.com/flutter_secure_storage');
  final messenger = binding.defaultBinaryMessenger;
  var prompts = 0;
  var passwordReads = 0;
  bool Function()? respond;

  setUp(() {
    prompts = 0;
    passwordReads = 0;
    respond = null;
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'strongBiometricsAvailable') return true;
      prompts++;
      expect(call.method, 'authenticate');
      expect(call.arguments, {'device': _pc.name});
      return respond!();
    });
    messenger.setMockMethodCallHandler(vault, (call) async {
      if (call.method == 'containsKey') return true;
      expect(call.method, 'read');
      final options = (call.arguments as Map)['options'] as Map;
      expect(options['requireBiometricsPerOperation'], 'true');
      expect(options['storageNamespace'], startsWith('wirehelm_pc_admin_v1_'));
      passwordReads++;
      return 'synthetic-password';
    });
  });

  tearDown(() {
    messenger.setMockMethodCallHandler(channel, null);
    messenger.setMockMethodCallHandler(vault, null);
  });

  Future<PlasmaDesktopPreparation> prepare(
    _DesktopSession session, {
    bool Function()? cancelled,
    bool allowFirstSignIn = false,
    Future<bool> Function()? canSignIn,
  }) {
    addTearDown(session.dispose);
    return preparePlasmaDesktop(
      device: _pc,
      session: session,
      cancelled: cancelled ?? () => false,
      allowFirstSignIn: allowFirstSignIn,
      canSignIn: canSignIn,
    );
  }

  test('opens an unlocked desktop without asking for authentication', () async {
    final session = _DesktopSession(['ready']);
    expect(
      await prepare(session, allowFirstSignIn: true),
      PlasmaDesktopPreparation.ready,
    );
    expect(session.commands, ['sh -s']);
    expect(prompts, 0);
    expect(passwordReads, 0);
  });

  test('phone authentication unlocks the probed session', () async {
    final session = _DesktopSession(['locked c2', 'ready']);
    respond = () {
      expect(session.commands, ['sh -s']);
      return true;
    };
    expect(await prepare(session), PlasmaDesktopPreparation.ready);
    expect(session.commands, ['sh -s', 'sh -s -- c2']);
    expect(prompts, 1);
  });

  test('cancelling authentication leaves the desktop locked', () async {
    final session = _DesktopSession(['locked c2']);
    respond = () => false;
    expect(await prepare(session), PlasmaDesktopPreparation.cancelled);
    expect(session.commands, ['sh -s']);
  });

  test('an abandoned request cannot unlock after authentication', () async {
    final session = _DesktopSession(['locked c2']);
    var cancelled = false;
    respond = () {
      cancelled = true;
      return true;
    };
    expect(
      await prepare(session, cancelled: () => cancelled),
      PlasmaDesktopPreparation.cancelled,
    );
    expect(session.commands, ['sh -s']);
  });

  test(
    'rejects unlock if the SSH connection changed during the prompt',
    () async {
      final session = _DesktopSession(['locked c2']);
      respond = () {
        session.client = _Client();
        return true;
      };
      await expectLater(prepare(session), throwsStateError);
      expect(session.commands, ['sh -s']);
    },
  );

  test(
    'an unconfirmed display wake leaves the unlocked desktop usable',
    () async {
      final session = _DesktopSession(['display-unconfirmed']);
      expect(
        await prepare(session),
        PlasmaDesktopPreparation.displayUnconfirmed,
      );
      expect(prompts, 0);
    },
  );

  testWidgets(
    'CachyOS Power controls unlock directly without opening a stream',
    (tester) async {
      final session = _DesktopSession(['locked c2', 'ready']);
      addTearDown(session.dispose);
      respond = () => true;
      await tester.pumpWidget(
        MaterialApp(
          home: ControlsScreen(
            device: _pc,
            session: session,
            onDeviceUpdated: (_) async {},
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(Tab, 'Controls'));
      await tester.pumpAndSettle();
      final unlock = find.byTooltip('Unlock PC');
      expect(unlock, findsOneWidget);
      expect(find.byTooltip('Sign in to PC'), findsNothing);
      await tester.ensureVisible(unlock);
      await tester.tap(unlock.hitTestable());
      await tester.pumpAndSettle();
      expect(prompts, 1);
      expect(passwordReads, 0);
      expect(session.commands, ['sh -s', 'sh -s -- c2']);
      expect(find.text('PC is unlocked. Display is awake.'), findsOneWidget);
      expect(find.byType(ControlsScreen), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    },
  );

  test('a fresh boot reports the required Plasma sign-in', () async {
    final session = _DesktopSession(['sign-in']);
    await expectLater(
      prepare(session),
      throwsA(
        isA<StateError>().having(
          (error) => error.message,
          'message',
          contains('Sign in to Plasma'),
        ),
      ),
    );
    expect(prompts, 0);
    expect(session.commands, ['sh -s']);
  });

  test('Unlock PC signs in to a verified cold-boot greeter', () async {
    final session = _DesktopSession(['sign-in', 'ready c3', 'signed-in']);
    expect(
      await prepare(session, allowFirstSignIn: true),
      PlasmaDesktopPreparation.signedIn,
    );
    expect(session.greeterRequests, [
      {'action': 'probe'},
      {'action': 'sign-in', 'session': 'c3', 'password': 'synthetic-password'},
    ]);
    expect(passwordReads, 1);
    expect(prompts, 0);
  });

  test(
    'Unlock PC checks the desktop again if someone signed in locally',
    () async {
      final session = _DesktopSession([
        'sign-in',
        'already-signed-in',
        'locked c4',
        'ready',
      ]);
      respond = () => true;
      expect(
        await prepare(session, allowFirstSignIn: true),
        PlasmaDesktopPreparation.ready,
      );
      expect(session.greeterRequests, [
        {'action': 'probe'},
      ]);
      expect(session.commands.last, 'sh -s -- c4');
      expect(passwordReads, 0);
      expect(prompts, 1);
    },
  );

  test(
    'an abandoned Edge request cannot submit the first-sign-in password',
    () async {
      final session = _DesktopSession(['sign-in', 'ready c3']);
      var checks = 0;
      expect(
        await prepare(
          session,
          allowFirstSignIn: true,
          canSignIn: () async => ++checks == 1,
        ),
        PlasmaDesktopPreparation.cancelled,
      );
      expect(session.greeterRequests, [
        {'action': 'probe'},
      ]);
      expect(passwordReads, 1);
      expect(prompts, 0);
    },
  );

  test('a replaced connection cannot receive the greeter race retry', () async {
    final session = _DesktopSession(['sign-in', 'already-signed-in']);
    session.onReply = (reply) {
      if (reply == 'already-signed-in') session.client = _Client();
    };
    await expectLater(
      prepare(session, allowFirstSignIn: true),
      throwsStateError,
    );
    expect(session.commands, hasLength(2));
    expect(passwordReads, 0);
    expect(prompts, 0);
  });

  testWidgets('power authorization uses the shared biometric password', (
    tester,
  ) async {
    final session = _DesktopSession(['Interactive authentication required.']);
    addTearDown(session.dispose);
    late Future<bool> result;
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) {
            return TextButton(
              onPressed: () {
                result = requestPlasmaPower(
                  context,
                  device: _pc,
                  session: session,
                  action: PlasmaPowerAction.sleep,
                );
              },
              child: const Text('Test power'),
            );
          },
        ),
      ),
    );
    await tester.tap(find.text('Test power'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, 'Sleep'));
    await tester.pumpAndSettle();
    expect(await result, isTrue);
    expect(passwordReads, 1);
    expect(session.sudoCommands.single, contains('suspend'));
    expect(find.text('sudo password'), findsNothing);
  });

  test(
    'Edge power approval cannot be reused after its request is closed',
    () async {
      final session = _DesktopSession(['Interactive authentication required.']);
      addTearDown(session.dispose);
      var checks = 0;
      final accepted = await sendConfirmedPlasmaPower(
        device: _pc,
        session: session,
        action: PlasmaPowerAction.sleep,
        canContinue: () async => ++checks < 3,
        biometricsAvailable: () async => true,
      );
      expect(accepted, isFalse);
      expect(passwordReads, 1);
      expect(session.sudoCommands, isEmpty);
    },
  );
}
