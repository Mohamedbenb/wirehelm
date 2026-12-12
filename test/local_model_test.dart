import 'dart:async';
import 'dart:convert';

import 'package:dartssh2/dartssh2.dart';
import 'package:dartssh2/src/ssh_channel.dart'
    show SSHChannel; // ignore: implementation_imports
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:remote_control/screens/local_model_screen.dart';
import 'package:remote_control/services/local_model.dart';
import 'package:remote_control/services/local_model_chat.dart';
import 'package:remote_control/services/open_code.dart';
import 'package:remote_control/models/device.dart';
import 'package:remote_control/ssh/ssh_session.dart';

class _Channel extends Fake implements SSHChannel {
  final closed = Completer<void>();
  bool get destroyed => closed.isCompleted;
  @override
  void destroy() => closed.complete();
}

class _Session extends Fake implements SSHSession {
  _Session(List<int> output)
    : stdout = Stream.fromIterable(output.map((b) => Uint8List.fromList([b])));
  @override
  final _Channel channel = _Channel();
  @override
  final Stream<Uint8List> stdout;
  @override
  Stream<Uint8List> get stderr => const Stream.empty();
  @override
  final stdin = StreamController<Uint8List>.broadcast();
  late Uint8List input;
  @override
  void write(Uint8List data) => input = data;
  @override
  void kill(SSHSignal signal) {}
}

class _Client extends Fake implements SSHClient {
  final opens = <Completer<SSHSession>>[];
  @override
  Future<SSHSession> execute(
    String command, {
    SSHPtyConfig? pty,
    SSHX11Config? x11,
    Map<String, String>? environment,
  }) {
    final pending = Completer<SSHSession>();
    opens.add(pending);
    return pending.future;
  }
}

class _ConnectedDevice extends SshSession {
  @override
  final _Client client = _Client();
  @override
  bool get isConnected => true;
  final String _id;
  _ConnectedDevice([this._id = 'pc']);
  @override
  String get deviceId => _id;
  @override
  Future<Uint8List> run(
    String command, {
    Uint8List? input,
    Duration? timeout,
  }) async {
    final names = command.endsWith('/ps') ? ['small'] : ['small', 'large'];
    return Uint8List.fromList(
      utf8.encode(
        jsonEncode({
          'models': [
            for (final name in names) {'name': name},
          ],
        }),
      ),
    );
  }
}

class _OpenCodeDevice extends _ConnectedDevice {
  _OpenCodeDevice() : super('open-code-pc');
  String? command;

  @override
  Future<SSHSession> openShell({String? command}) async {
    this.command = command;
    throw StateError('Fixture terminal closed after checking the command.');
  }
}

void main() {
  const prompt = 'écho "λ"';
  const messages = [
    (role: 'user', content: 'first'),
    (role: 'assistant', content: 'ok'),
    (role: 'user', content: prompt),
  ];
  test(
    'streams fragmented Unicode and sends history as JSON on stdin',
    () async {
      final session = _Session(
        utf8.encode(
          '{"message":{"content":"ré"}}\n{"message":{"content":"ponse"},"done":true}\n',
        ),
      );
      final request = LocalModelRequest((command) async {
        expect(command, contains('127.0.0.1:11434/api/chat'));
        expect(command, isNot(contains(prompt)));
        return session;
      });
      expect(await request.reply(messages).toList(), ['ré', 'ponse']);
      final body = jsonDecode(utf8.decode(session.input));
      expect(body['model'], LocalModelRequest.model);
      expect(body['options']['num_ctx'], LocalModelRequest.contextSize);
      expect(body['messages'].map((m) => m['content']), [
        'first',
        'ok',
        prompt,
      ]);
      expect(session.channel.destroyed, isTrue);
    },
  );
  test('reports missing model and truncated streams', () async {
    for (final entry in {
      '{"error":"model example not found"}': 'downloading',
      '{"message":{"content":"partial"}}\n': 'before the reply was complete',
    }.entries) {
      final session = _Session(utf8.encode(entry.key));
      await expectLater(
        LocalModelRequest((_) async => session).reply(messages).drain<void>(),
        throwsA(
          isA<StateError>().having(
            (e) => e.message,
            'message',
            contains(entry.value),
          ),
        ),
      );
      expect(session.channel.destroyed, isTrue);
    }
  });
  test('releases a late SSH channel when stopped during open', () async {
    final opening = Completer<SSHSession>();
    final started = Completer<void>();
    final request = LocalModelRequest((_) {
      started.complete();
      return opening.future;
    });
    final done = expectLater(
      request.reply(messages).drain<void>(),
      throwsStateError,
    );
    await started.future;
    request.close();
    final session = _Session([]);
    opening.complete(session);
    await done;
    expect(session.channel.destroyed, isTrue);
  });
  test(
    'inventory, selection and generation details follow the chosen PC',
    () async {
      SharedPreferences.setMockInitialValues({});
      final session = _ConnectedDevice();
      final inventory = await ModelInventory.read(session, 'pc');
      expect(inventory.installed, ['large', 'small']);
      expect(inventory.loaded, {'small'});
      await expectLater(
        ModelInventory.read(session, 'other'),
        throwsStateError,
      );
      final chat = LocalModelChat('pc');
      await chat.initialized;
      await chat.select('small');
      await chat.setBudget(24000);
      await chat.setBudget(4095);
      final reopened = LocalModelChat('pc');
      await reopened.initialized;
      expect(reopened.model, 'small');
      expect(reopened.budget, 24000);
      final other = LocalModelChat('other');
      await other.initialized;
      expect(other.model, LocalModelRequest.model);
      chat.draft = 'hello';
      final done = chat.send(session);
      await Future<void>.delayed(Duration.zero);
      final channel = _Session(
        utf8.encode(
          '{"message":{"content":"Hello"},"done":true,"prompt_eval_count":80,"eval_count":12,"eval_duration":1000000000,"load_duration":500000000}',
        ),
      );
      session.client.opens.single.complete(channel);
      await done;
      final body = jsonDecode(utf8.decode(channel.input));
      expect(body['model'], 'small');
      expect(body['options']['num_ctx'], 24000);
      expect(
        chat.metrics,
        '80 / 24000 prompt tokens · 0.50 s load · 12.0 tokens/s',
      );
    },
  );
  test(
    'an in-flight reply remains attached to its PC after switching tools',
    () async {
      SharedPreferences.setMockInitialValues({});
      final session = _ConnectedDevice('resume');
      final chat = LocalModelChat.forDevice(session.deviceId);
      await chat.initialized;
      chat.draft = 'first';
      final pending = chat.send(session);
      await Future<void>.delayed(Duration.zero);
      expect(chat.busy, isTrue);
      final other = LocalModelChat.forDevice('second-PC');
      expect(other.busy, isFalse);
      expect(other.messages, isEmpty);
      final samePc = LocalModelChat.forDevice('resume');
      expect(samePc.busy, isTrue);
      session.client.opens.single.complete(
        _Session(utf8.encode('{"message":{"content":"arrived"},"done":true}')),
      );
      await pending;
      expect(samePc.messages.last.content, 'arrived');
      expect(samePc.busy, isFalse);
    },
  );
  test('compaction keeps the transcript and sends its saved summary with recent turns', () async {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
    final session = _ConnectedDevice('compact');
    final chat = LocalModelChat(session.deviceId);
    await chat.initialized;
    chat.messages.addAll([
      (role: 'user', content: 'Old project instructions'),
      (role: 'assistant', content: 'Old response with extra detail'),
      (role: 'user', content: 'Review this.\n\nFile: notes.txt\nExact text'),
      (role: 'assistant', content: 'Reviewed the file'),
      (role: 'user', content: 'Keep the heading'),
      (role: 'assistant', content: 'The heading stays'),
    ]);
    await chat.setRemember(true);
    final pending = chat.compact(session);
    await Future<void>.delayed(Duration.zero);
    final compact = _Session(
      utf8.encode('{"message":{"content":"Project summary"},"done":true}'),
    );
    session.client.opens.single.complete(compact);
    expect(await pending, isTrue);
    final summaryRequest = jsonDecode(utf8.decode(compact.input));
    expect(summaryRequest['think'], isFalse);
    expect(summaryRequest['messages'].last['content'], contains('Old project'));
    expect(
      summaryRequest['messages'].last['content'],
      isNot(contains('notes.txt')),
    );
    expect(chat.messages.length, 6);
    await Future<void>.delayed(Duration.zero);
    final reopened = LocalModelChat(session.deviceId);
    await reopened.initialized;
    expect(reopened.compactedMessages, 2);
    expect(reopened.messages, chat.messages);
    reopened.draft = 'Continue';
    final next = reopened.send(session);
    await Future<void>.delayed(Duration.zero);
    final answer = _Session(
      utf8.encode('{"message":{"content":"Continuing"},"done":true}'),
    );
    session.client.opens.last.complete(answer);
    await next;
    final body = jsonDecode(utf8.decode(answer.input));
    final turns = body['messages'] as List;
    expect(turns.first['content'], contains('Project summary'));
    expect(turns[1]['content'], contains('File: notes.txt\nExact text'));
    expect(turns.last['content'], 'Continue');
    expect(turns.toString(), isNot(contains('Old project instructions')));
  });
  test(
    'canceling auto-compaction keeps the unsent draft and original history',
    () async {
      SharedPreferences.setMockInitialValues({});
      final session = _ConnectedDevice('auto-compact');
      final chat = LocalModelChat(session.deviceId);
      await chat.initialized;
      await chat.setAutoCompact(true);
      await chat.setBudget(4096);
      for (var i = 0; i < 3; i++) {
        chat.messages.addAll([
          (role: 'user', content: 'Question $i ${'x' * 1200}'),
          (role: 'assistant', content: 'Answer $i ${'y' * 1200}'),
        ]);
      }
      chat.draft = 'Unsent follow-up';
      final pending = chat.send(session);
      await Future<void>.delayed(Duration.zero);
      expect(chat.compacting, isTrue);
      chat.stop();
      session.client.opens.single.complete(
        _Session(utf8.encode('{"message":{"content":"Late"},"done":true}')),
      );
      await pending;
      expect(chat.compactedMessages, 0);
      expect(chat.messages.length, 6);
      expect(chat.draft, 'Unsent follow-up');
      expect(chat.busy, isFalse);
    },
  );
  test(
    'opt-in history survives reopening and disabling it removes the saved copy',
    () async {
      SharedPreferences.setMockInitialValues({});
      FlutterSecureStorage.setMockInitialValues({});
      final chat = LocalModelChat('remember');
      await chat.initialized;
      chat.messages.add((role: 'user', content: 'selected excerpt'));
      await chat.setRemember(true);
      await Future<void>.delayed(Duration.zero);
      final reopened = LocalModelChat('remember');
      await reopened.initialized;
      expect(reopened.remember, isTrue);
      expect(reopened.messages.single.content, 'selected excerpt');
      await reopened.setRemember(false);
      await Future<void>.delayed(Duration.zero);
      expect(
        await const FlutterSecureStorage().read(key: 'chat.history.remember'),
        isNull,
      );
      expect(reopened.messages.single.content, 'selected excerpt');
    },
  );
  testWidgets(
    'OpenCode launches a dedicated SSH terminal for the chosen PC folder',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      final session = _OpenCodeDevice();
      addTearDown(session.dispose);
      const device = Device(
        id: 'open-code-pc',
        name: 'PC',
        host: 'localhost',
        port: 22,
        username: 'test',
        shellStyle: 'linux',
        commands: [],
      );
      await tester.pumpWidget(
        MaterialApp(
          home: LocalModelScreen(
            deviceId: device.id,
            deviceName: device.name,
            device: device,
            session: session,
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('OpenCode'));
      await tester.pumpAndSettle();
      final project = find.widgetWithText(
        TextFormField,
        'Project folder on the PC',
      );
      await tester.enterText(project, 'relative');
      await tester.tap(find.text('Open'));
      await tester.pumpAndSettle();
      expect(
        find.text('Enter an absolute path or a path starting with ~/.'),
        findsOneWidget,
      );
      expect(session.command, isNull);
      await tester.enterText(project, '~/Projects/Test project');
      await tester.tap(find.text('Open'));
      await tester.pumpAndSettle();
      expect(session.command, openCodeCommand('~/Projects/Test project'));
      expect(session.existingTerminal, isNull);
      expect(
        (await SharedPreferences.getInstance()).getString(
          'openCode.directory.${device.id}',
        ),
        '~/Projects/Test project',
      );
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets('text files are inserted into the draft without sending', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    final session = _ConnectedDevice('pc-text-file');
    addTearDown(session.dispose);
    const channel = MethodChannel('remote_control/uploads');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    var tooLarge = false;
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'pick') {
        return {'uri': 'content://example/notes', 'name': 'notes.txt'};
      }
      expect(call.method, 'readTextFile');
      expect(call.arguments, {'uri': 'content://example/notes'});
      if (tooLarge) throw PlatformException(code: 'TEXT_FILE_TOO_LARGE');
      return utf8.encode('Line 1\nRésumé');
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    await tester.pumpWidget(
      MaterialApp(
        home: LocalModelScreen(
          deviceId: session.deviceId,
          deviceName: 'PC',
          session: session,
        ),
      ),
    );
    await tester.pumpAndSettle();
    final field = find.byType(TextField);
    final insert = find.byTooltip('Insert text file');
    await tester.enterText(field, 'Summarize this.');
    await tester.tap(insert);
    await tester.pumpAndSettle();
    const expected = 'Summarize this.\n\nFile: notes.txt\nLine 1\nRésumé';
    expect(tester.widget<TextField>(field).controller!.text, expected);
    expect(session.client.opens, isEmpty);
    tooLarge = true;
    await tester.tap(insert);
    await tester.pumpAndSettle();
    expect(
      find.text('Choose a text file of 32 KiB or smaller.'),
      findsOneWidget,
    );
    expect(tester.widget<TextField>(field).controller!.text, expected);
  });

  testWidgets(
    'terminal selection is a draft; Markdown code returns to the composer',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      const device = Device(
        id: 'pc-selection',
        port: 22,
        name: 'PC',
        host: 'localhost',
        username: 'test',
        commands: [],
      );
      final chat = LocalModelChat.forDevice(device.id);
      chat.messages.add((
        role: 'assistant',
        content: 'Try this:\n```sh\npwd\n```',
      ));
      String? returned;
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (ctx) => TextButton(
              onPressed: () async {
                returned = await LocalModelScreen.open(
                  ctx,
                  device,
                  _ConnectedDevice(device.id),
                  'Terminal output: error',
                  fromTerminal: true,
                );
              },
              child: const Text('Terminal'),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Terminal'));
      await tester.pumpAndSettle();
      expect(
        tester.widget<TextField>(find.byType(TextField)).controller!.text,
        'Terminal output: error',
      );
      expect(find.byTooltip('Copy code'), findsOneWidget);
      // Reopen the same per-device chat with its own live SSH connection.
      expect(LocalModelChat.forDevice(device.id), same(chat));
      expect(chat.messages.length, 1);
      await tester.tap(find.byTooltip('Paste into terminal'));
      await tester.pumpAndSettle();
      expect(returned, 'pwd');
      expect(chat.draft, 'Terminal output: error');
    },
  );
  testWidgets(
    'failed prompt survives retry and a stopped request cannot replace the next reply',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      final session = _ConnectedDevice();
      await tester.pumpWidget(
        MaterialApp(
          home: LocalModelScreen(
            deviceId: 'pc',
            deviceName: 'Desktop',
            session: session,
          ),
        ),
      );
      await tester.pumpAndSettle();
      final field = find.byType(TextField);
      final send = find.byWidgetPredicate(
        (w) => w is IconButton && w.tooltip == 'Send message',
      );
      Future<void> start() async {
        // Drive SSH stream cleanup on the real event loop. Flutter widget
        // frames stay under the tester's control.
        await tester.runAsync(() async {
          tester.widget<IconButton>(send).onPressed!();
        });
        await tester.pump();
      }

      Future<void> finish(int index, String data) async {
        await tester.runAsync(() async {
          final reply = _Session(utf8.encode(data));
          session.client.opens[index].complete(reply);
          await reply.channel.closed.future.timeout(const Duration(seconds: 3));
        });
        await tester.pumpAndSettle();
      }

      await tester.enterText(field, prompt);
      await start();
      await finish(0, '{"error":"model tag not found"}');
      expect(find.textContaining('If it is downloading'), findsOneWidget);
      expect(tester.widget<TextField>(field).controller!.text, prompt);
      await start();
      await tester.tap(find.byTooltip('Stop reply'));
      await tester.pump();
      await start();
      final stopped = _Session(
        utf8.encode('{"message":{"content":"stale"},"done":true}'),
      );
      session.client.opens[1].complete(stopped);
      await finish(2, '{"message":{"content":"fresh"},"done":true}');
      expect(stopped.channel.destroyed, isTrue);
      expect(find.text('stale'), findsNothing);
      expect(find.text('fresh', findRichText: true), findsOneWidget);
      await tester.tap(find.byTooltip('New chat'));
      await tester.pumpAndSettle();
      expect(find.text('fresh', findRichText: true), findsNothing);
    },
  );
}
