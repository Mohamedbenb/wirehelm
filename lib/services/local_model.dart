import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:dartssh2/dartssh2.dart';

/// One chat request on an already authenticated SSH connection.
class LocalModelRequest {
  static const model = 'huihui_ai/qwen2.5-coder-abliterate:14b-instruct';
  static const contextSize = 32768;
  static const _command =
      'exec curl -q --silent --show-error --no-buffer --noproxy "*" '
      '--connect-timeout 5 -H "Content-Type: application/json" '
      '--data-binary @- http://127.0.0.1:11434/api/chat';

  final Future<SSHSession> Function(String command) _execute;
  SSHSession? _channel;
  bool _closed = false;

  final String selectedModel;
  final String keep;
  final int budget;
  ModelMetrics? metrics;
  LocalModelRequest(
    this._execute, {
    this.selectedModel = model,
    this.keep = '5m',
    this.budget = contextSize,
  });

  Future<SSHSession> _open() async {
    final channel = await _execute(_command);
    _channel = channel;
    if (_closed) {
      close();
      throw StateError('Chat request ended.');
    }
    return channel;
  }

  void close() {
    _closed = true;
    final channel = _channel;
    _channel = null;
    if (channel == null) return;
    try {
      channel.kill(SSHSignal.TERM);
    } catch (_) {
      // The remote end can exit before cancellation reaches it.
    } finally {
      channel.channel.destroy();
    }
  }

  Stream<String> reply(
    List<({String role, String content})> messages, {
    bool summarize = false,
  }) async* {
    try {
      final channel = await _open().timeout(const Duration(seconds: 15));
      // Drain diagnostics immediately, even when the user stops mid-stream.
      var diagnostic = '';
      final stderr = channel.stderr
          .cast<List<int>>()
          .transform(const Utf8Decoder(allowMalformed: true))
          .listen((text) {
            if (diagnostic.length < 1024) {
              diagnostic += text.substring(
                0,
                text.length.clamp(0, 1024 - diagnostic.length),
              );
            }
          }, onError: (Object _) {});
      try {
        channel.write(
          Uint8List.fromList(
            utf8.encode(
              jsonEncode({
                'model': selectedModel,
                'messages': [
                  for (final m in messages)
                    {'role': m.role, 'content': m.content},
                ],
                'stream': true,
                if (summarize) 'think': false,
                'keep_alive': int.tryParse(keep) ?? keep,
                'options': {
                  'num_ctx': budget,
                  if (summarize) 'num_predict': 768,
                },
              }),
            ),
          ),
        );
        await channel.stdin.close().timeout(const Duration(seconds: 15));
        await for (final line
            in channel.stdout
                .cast<List<int>>()
                .transform(utf8.decoder)
                .transform(const LineSplitter())
                .timeout(const Duration(minutes: 3))) {
          if (_closed) return;
          if (line.trim().isEmpty) continue;
          final event = jsonDecode(line);
          if (event is! Map) throw const FormatException('Invalid chat event');
          if (event['error'] case final String detail) {
            if (detail.contains('model') && detail.contains('not found')) {
              throw StateError(
                'The model is not available on this PC yet. '
                'If it is downloading, wait for it to finish and send again.',
              );
            }
            throw StateError(detail);
          }
          final message = event['message'];
          final delta = message is Map ? message['content'] : null;
          if (delta is String && delta.isNotEmpty) yield delta;
          if (event['done'] == true) {
            if (summarize && event['done_reason'] == 'length') {
              throw StateError('The context summary was cut short.');
            }
            metrics = ModelMetrics.from(event, budget);
            return;
          }
        }
        if (!_closed) {
          throw StateError(
            diagnostic.trim().isEmpty
                ? 'The connection closed before the reply was complete.'
                : 'Could not finish the Ollama request: ${diagnostic.trim()}',
          );
        }
      } finally {
        await stderr.cancel();
      }
    } finally {
      close();
    }
  }
}

class ModelMetrics {
  final int? prompt, generated, evaluationNs, loadNs;
  final int budget;
  ModelMetrics.from(Map event, this.budget)
    : prompt = event['prompt_eval_count'] as int?,
      generated = event['eval_count'] as int?,
      evaluationNs = event['eval_duration'] as int?,
      loadNs = event['load_duration'] as int?;

  String get label => [
    if (prompt != null) '$prompt / $budget prompt tokens',
    if (loadNs != null) '${(loadNs! / 1e9).toStringAsFixed(2)} s load',
    if (evaluationNs != null && evaluationNs! > 0 && generated != null)
      '${(generated! * 1e9 / evaluationNs!).toStringAsFixed(1)} tokens/s',
  ].join(' · ');
}
