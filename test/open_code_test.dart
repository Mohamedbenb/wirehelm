import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:remote_control/services/open_code.dart';

void main() {
  test('OpenCode folders use PC paths and reject control characters', () {
    expect(validOpenCodeDirectory('~/Projects/Wirehelm'), isTrue);
    expect(validOpenCodeDirectory("/home/me/project's files"), isTrue);
    for (final path in ['', 'relative', 'ssh://host/project', '/tmp/a\nb']) {
      expect(validOpenCodeDirectory(path), isFalse);
      expect(() => openCodeCommand(path), throwsArgumentError);
    }
  });

  test(
    'OpenCode receives a quoted project path and interactive permissions',
    () async {
      final home = await Directory.systemTemp.createTemp(
        'wirehelm-opencode-test-',
      );
      addTearDown(() => home.delete(recursive: true));
      const name = r"QA 'project' \$(false)";
      final project = await Directory('${home.path}/$name').create();
      final binary = File('${home.path}/.local/bin/opencode');
      await binary.parent.create(recursive: true);
      await binary.writeAsString(r'''#!/bin/sh
printf '%s\n' "$PWD" "$@" "$OPENCODE_CONFIG_CONTENT"
''');
      expect((await Process.run('chmod', ['u+x', binary.path])).exitCode, 0);
      final shells = [
        '/bin/sh',
        if (File('/usr/bin/fish').existsSync()) '/usr/bin/fish',
      ];
      for (final shell in shells) {
        final process = await Process.run(
          shell,
          ['-c', openCodeCommand('~/$name')],
          environment: {'HOME': home.path},
        );
        expect(process.exitCode, 0, reason: process.stderr.toString());
        final lines = (process.stdout as String).trimRight().split('\n');
        expect(lines.take(7), [
          project.path,
          '--pure',
          '--hostname',
          '127.0.0.1',
          '--model',
          openCodeModel,
          project.path,
        ]);
        final config = jsonDecode(lines.last) as Map<String, dynamic>;
        expect(config['permission'], containsPair('edit', 'ask'));
        expect(config['permission'], containsPair('bash', 'ask'));
        expect(config['small_model'], openCodeModel);
      }
    },
    skip: !Platform.isLinux,
  );
}
