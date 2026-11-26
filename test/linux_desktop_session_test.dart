import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:remote_control/models/device.dart';
import 'package:remote_control/services/linux_desktop.dart';
import 'package:remote_control/services/remote_keyboard.dart';
import 'package:remote_control/ssh/ssh_session.dart';

class _DesktopSession extends Fake implements SshSession {
  _DesktopSession(this.directory);
  final Directory directory;
  final environment = <String, String>{};
  @override
  bool get isConnected => true;
  @override
  String get deviceId => 'pc';

  @override
  Future<Uint8List> run(
    String command, {
    Uint8List? input,
    Duration? timeout,
  }) async {
    // Exercise the shipped shell probe with isolated display sockets and tools.
    final result = await Process.run(
      '/bin/sh',
      ['-c', command.replaceAll(r'/run/user/$(id -u)', directory.path)],
      includeParentEnvironment: false,
      environment: {'PATH': directory.path, ...environment},
    );
    expect(result.exitCode, 0, reason: result.stderr.toString());
    return utf8.encode(result.stdout.toString() + result.stderr.toString());
  }
}

void main() {
  group('Linux graphical session detection', () {
    late _DesktopSession ssh;
    late Directory directory;
    setUp(() async {
      directory = await Directory.systemTemp.createTemp('wirehelm-session-');
      ssh = _DesktopSession(directory);
      for (final name in ['sh', 'id', 'head', 'sed']) {
        await Link('${directory.path}/$name').create('/usr/bin/$name');
      }
      Future<void> tool(String name, String body) async {
        final file = File('${directory.path}/$name');
        await file.writeAsString('#!/bin/sh\n$body\n');
        final mode = await Process.run('chmod', ['700', file.path]);
        expect(mode.exitCode, 0);
      }

      await tool('loginctl', r'''
case "$1" in
  show-user) printf '%s\n' "$TEST_SESSION" ;;
  show-session) printf '%s\n' "$TEST_TYPE" ;;
esac''');
      await tool('xset', r'''[ "$TEST_X11" = yes ]''');
    });
    tearDown(() => directory.delete(recursive: true));

    test('first login screen stops before sending keyboard input', () async {
      const device = Device(
        id: 'pc',
        name: 'PC',
        host: 'test',
        username: 'test',
        port: 22,
        commands: [],
      );
      await expectLater(
        sendRemoteKeyboard(device, ssh, windows: false, key: 'Enter'),
        throwsA(
          isA<StateError>().having(
            (e) => e.message,
            'message',
            contains('sign in on the PC once'),
          ),
        ),
      );
    });

    test(
      'active Wayland socket works with relative and absolute names',
      () async {
        final path = '${directory.path}/wayland-2';
        final socket = await ServerSocket.bind(
          InternetAddress(path, type: InternetAddressType.unix),
          0,
        );
        try {
          for (final name in ['wayland-2', path]) {
            ssh.environment['WAYLAND_DISPLAY'] = name;
            expect(await usesWayland(ssh), isTrue);
          }
        } finally {
          await socket.close();
        }
      },
    );

    test(
      'missing Wayland socket never selects the X11 compatibility server',
      () async {
        ssh.environment.addAll({
          'TEST_SESSION': '3',
          'TEST_TYPE': 'wayland',
          'TEST_X11': 'yes',
        });
        await expectLater(usesWayland(ssh), throwsA(isA<StateError>()));
      },
    );

    test(
      'X11 works with logind or an independently responding X server',
      () async {
        ssh.environment.addAll({'TEST_SESSION': '3', 'TEST_TYPE': 'x11'});
        expect(await usesWayland(ssh), isFalse);
        ssh.environment.clear();
        ssh.environment['TEST_X11'] = 'yes';
        expect(await usesWayland(ssh), isFalse);
      },
    );
  }, skip: !Platform.isLinux);
}
