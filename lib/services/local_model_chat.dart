import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../ssh/ssh_session.dart';
import 'local_model.dart';

typedef ChatTurn = ({String role, String content});

class LocalModelChat extends ChangeNotifier {
  static final _devices = <String, LocalModelChat>{};
  static LocalModelChat forDevice(String id) =>
      _devices.putIfAbsent(id, () => LocalModelChat(id));
  LocalModelChat(this.id);

  final String id;
  final messages = <ChatTurn>[];
  final reply = StringBuffer();
  final replyDetails = <int, String>{};
  String draft = '', model = LocalModelRequest.model;
  String? error, metrics;
  bool remember = false;
  String keep = '5m';
  int budget = LocalModelRequest.contextSize;
  static const minimumBudget = 4096;
  static const maximumBudget = 1048576;

  static List<int> contextChoices(int current) => {
    4096,
    8192,
    16384,
    24576,
    32768,
    65536,
    131072,
    262144,
    524288,
    1048576,
    current,
  }.toList()..sort();

  static String contextLabel(int tokens) =>
      tokens % 1024 == 0 ? '${tokens ~/ 1024}K tokens' : '$tokens tokens';

  static bool supportsBudget(int value) =>
      value >= minimumBudget && value <= maximumBudget;

  Future<void> setBudget(int value) async {
    if (!supportsBudget(value)) return;
    await (await SharedPreferences.getInstance()).setInt(
      'chat.context.$id',
      value,
    );
    budget = value;
    notifyListeners();
  }

  static const idleTimes = {
    '0': 'Immediately after a reply',
    '5m': '5 minutes',
    '15m': '15 minutes',
    '1h': '1 hour',
    '-1': 'Until unloaded',
  };
  Future<void> setKeep(String value) async {
    if (!idleTimes.containsKey(value)) return;
    await (await SharedPreferences.getInstance()).setString(
      'chat.keepAlive.$id',
      value,
    );
    keep = value;
    notifyListeners();
  }

  LocalModelRequest? _request;
  bool get busy => _request != null;
  late final Future<void> initialized = _restore();
  Future<void> _writes = Future.value();
  static const _secure = FlutterSecureStorage();

  Future<void> _restore() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      model = prefs.getString('chat.model.$id') ?? model;
      final savedBudget = prefs.getInt('chat.context.$id');
      if (savedBudget != null && supportsBudget(savedBudget)) {
        budget = savedBudget;
      }
      keep = prefs.getString('chat.keepAlive.$id') ?? '5m';
      remember = prefs.getBool('chat.keep.$id') ?? false;
      if (remember) {
        final raw = await _secure.read(key: 'chat.history.$id');
        if (raw != null) {
          final data = jsonDecode(raw) as List;
          for (final m in data) {
            if (m['metrics'] case final String details) {
              replyDetails[messages.length] = details;
            }
            messages.add((
              role: m['role'] as String,
              content: m['content'] as String,
            ));
          }
        }
      }
    } catch (_) {
      error = 'Could not load chat preferences.';
    }
    notifyListeners();
  }

  void _save() {
    final history = remember && messages.isNotEmpty
        ? jsonEncode([
            for (final (i, m) in messages.indexed)
              {
                'role': m.role,
                'content': m.content,
                if (replyDetails.containsKey(i)) 'metrics': replyDetails[i],
              },
          ])
        : null;
    _writes = _writes
        .then((_) async {
          if (history == null) {
            await _secure.delete(key: 'chat.history.$id');
          } else {
            await _secure.write(key: 'chat.history.$id', value: history);
          }
        })
        .catchError((Object _) {
          error = 'Could not update saved history.';
          notifyListeners();
        });
  }

  Future<void> setRemember(bool enabled) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool('chat.keep.$id', enabled);
    remember = enabled;
    _save();
    notifyListeners();
  }

  Future<void> select(String name) async {
    if (busy) return;
    model = name;
    notifyListeners();
    await (await SharedPreferences.getInstance()).setString(
      'chat.model.$id',
      name,
    );
  }

  void reset() {
    _request?.close();
    _request = null;
    messages.clear();
    replyDetails.clear();
    reply.clear();
    error = metrics = null;
    draft = '';
    if (remember) _save();
    notifyListeners();
  }

  void stop() {
    if (!busy) return;
    _request!.close();
    _request = null;
    if (reply.isNotEmpty) {
      if (metrics?.isNotEmpty == true) replyDetails[messages.length] = metrics!;
      messages.add((role: 'assistant', content: reply.toString()));
    } else {
      final prompt = messages.removeLast().content;
      draft = draft.isEmpty ? prompt : '$prompt\n\n$draft';
    }
    reply.clear();
    if (remember) _save();
    notifyListeners();
  }

  Future<void> send(SshSession session) async {
    await initialized;
    final prompt = draft.trim();
    final client = session.client;
    if (busy ||
        prompt.isEmpty ||
        session.deviceId != id ||
        !session.isConnected ||
        client == null) {
      return;
    }
    final request = LocalModelRequest(
      (c) => client.execute(c),
      selectedModel: model,
      keep: keep,
      budget: budget,
    );
    _request = request;
    error = metrics = null;
    messages.add((role: 'user', content: prompt));
    draft = '';
    notifyListeners();
    try {
      await for (final delta in request.reply(List.of(messages))) {
        if (_request != request) return;
        reply.write(delta);
        notifyListeners();
      }
      if (_request == request) metrics = request.metrics?.label;
    } on TimeoutException {
      if (_request == request) {
        error = 'Ollama took too long to respond. Check the PC and try again.';
      }
    } on StateError catch (e) {
      if (_request == request) error = e.message;
    } catch (_) {
      if (_request == request) {
        error = 'Could not read a reply from Ollama. Check the PC connection.';
      }
    } finally {
      if (_request == request) stop();
    }
  }
}

class ModelInventory {
  final List<String> installed;
  final Set<String> loaded;
  final Map<String, String> memory;
  ModelInventory(this.installed, this.loaded, this.memory);

  static Future<ModelInventory> read(
    SshSession session,
    String deviceId,
  ) async {
    if (!session.isConnected || session.deviceId != deviceId) {
      throw StateError('Reconnect to this PC.');
    }
    Future<List<dynamic>> rows(String endpoint) async {
      final bytes = await session.run(
        'exec curl -q -fsS --noproxy "*" --max-time 5 http://127.0.0.1:11434/api/$endpoint',
        timeout: const Duration(seconds: 8),
      );
      final data = jsonDecode(utf8.decode(bytes)) as Map;
      return data['models'] as List;
    }

    final inventory = await Future.wait([rows('tags'), rows('ps')]);
    final installed = [for (final row in inventory.first) row['name'] as String]
      ..sort();
    final memory = <String, String>{};
    for (final row in inventory.last) {
      final vram = row['size_vram'];
      final expires = DateTime.tryParse(row['expires_at']?.toString() ?? '')
          ?.toLocal();
      memory[row['name']] = [
        'Loaded in memory',
        if (vram is num) '${(vram / 1073741824).toStringAsFixed(1)} GiB VRAM',
        if (expires != null && expires.year <= DateTime.now().year + 1)
          'idle expiry ${expires.hour.toString().padLeft(2, '0')}:${expires.minute.toString().padLeft(2, '0')}',
      ].join(' · ');
    }
    return ModelInventory(installed, memory.keys.toSet(), memory);
  }
}
