import 'dart:convert';

import 'linux_desktop.dart';

const openCodeModel = 'ollama/wirehelm-nemotron-bolt:8k';

bool validOpenCodeDirectory(String path) =>
    (path.startsWith('/') || path.startsWith('~/')) &&
    !path.codeUnits.any((character) => character < 32 || character == 127);

String openCodeCommand(String directory) {
  if (!validOpenCodeDirectory(directory)) {
    throw ArgumentError('Use an absolute PC path or a path starting with ~/.');
  }
  final path = base64Encode(utf8.encode(directory));
  final config = jsonEncode({
    'autoupdate': false,
    'share': 'disabled',
    'enabled_providers': ['ollama'],
    'model': openCodeModel,
    'small_model': openCodeModel,
    'permission': {
      'edit': 'ask',
      'bash': 'ask',
      'external_directory': 'ask',
      'webfetch': 'deny',
      'websearch': 'deny',
    },
  });
  const setup = r'''
project=$(printf '%s' "$1" | base64 -d) || exit 1
case "$project" in '~/'*) project="$HOME/${project#*/}" ;; esac
cd -- "$project" || exit 1
opencode="$HOME/.local/bin/opencode"
if [ ! -x "$opencode" ]; then
  opencode=$(command -v opencode) || {
    printf '%s\n' 'Install OpenCode on this PC and configure the local Ollama model.'
    exit 1
  }
fi
''';
  final script =
      '$setup\nexport OPENCODE_CONFIG_CONTENT=${desktopShellQuote(config)}\n'
      'exec "\$opencode" --pure --hostname 127.0.0.1 '
      '--model $openCodeModel "\$PWD"';
  return 'sh -c ${desktopShellQuote(script)} wirehelm-opencode $path';
}
