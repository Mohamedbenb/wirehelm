import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';

import 'dart:typed_data' show BytesBuilder;

class _DownloadDigest implements Sink<Digest> {
  Digest? value;

  @override
  void add(Digest data) => value = data;

  @override
  void close() {}
}

class DownloadStore {
  static const _channel = MethodChannel('remote_control/downloads');
  static Future<void> save(
    String name,
    Stream<Uint8List> bytes, {
    void Function(int)? onProgress,
    int? expectedBytes,
    String? expectedSha256,
    bool Function()? cancelled,
  }) async {
    final id = await _channel.invokeMethod<String>('begin', {'name': name});
    await _write(
      id,
      (_) => bytes,
      expectedBytes: expectedBytes,
      expectedSha256: expectedSha256,
      onProgress: onProgress,
      cancelled: cancelled,
    );
  }

  static Future<void> saveResumable(
    String name,
    Stream<Uint8List> Function(int offset) read, {
    required int size,
    required String sha256,
    int? modified,
    void Function(int)? onProgress,
    bool Function()? cancelled,
    void Function()? onVerify,
  }) async {
    final opened = await _channel.invokeMapMethod<String, dynamic>(
      'beginResume',
      {'name': name, 'size': size, 'sha256': sha256, 'modified': modified},
    );
    await _write(
      opened!['id'] as String,
      read,
      offset: opened['offset'] as int,
      expectedBytes: size,
      resumable: true,
      onProgress: onProgress,
      cancelled: cancelled,
      onVerify: onVerify,
    );
  }

  static Future<void> discardPartial(String sha256) =>
      _channel.invokeMethod<void>('discardResume', {'sha256': sha256});

  static Future<void> _write(
    String? id,
    Stream<Uint8List> Function(int offset) read, {
    int offset = 0,
    bool resumable = false,
    void Function(int)? onProgress,
    int? expectedBytes,
    String? expectedSha256,
    bool Function()? cancelled,
    void Function()? onVerify,
  }) async {
    var received = offset;
    final buffer = BytesBuilder(copy: false);
    final digest = _DownloadDigest();
    final hash = expectedSha256 == null
        ? null
        : sha256.startChunkedConversion(digest);
    final clock = Stopwatch()..start();
    var lastProgress = -100;
    Future<void> pendingWrite = Future<void>.value();
    Future<void> flush() async {
      if (buffer.isEmpty) return;
      final chunk = buffer.takeBytes();
      await pendingWrite;
      pendingWrite = _channel
          .invokeMethod<void>('append', {'id': id, 'bytes': chunk})
          .then((_) {
            received += chunk.length;
            if (clock.elapsedMilliseconds - lastProgress >= 100) {
              onProgress?.call(received);
              lastProgress = clock.elapsedMilliseconds;
            }
          });
      pendingWrite.ignore();
    }

    try {
      onProgress?.call(offset);
      if (cancelled?.call() == true) throw StateError('Transfer cancelled');
      await for (final chunk in read(offset)) {
        if (cancelled?.call() == true) throw StateError('Transfer cancelled');
        hash?.add(chunk);
        buffer.add(chunk);
        if (buffer.length >= 512 * 1024) await flush();
      }
      await flush();
      await pendingWrite;
      if (cancelled?.call() == true) throw StateError('Transfer cancelled');
      if (expectedBytes != null && received != expectedBytes) {
        throw StateError('Incomplete download');
      }
      hash?.close();
      if (expectedSha256 != null &&
          digest.value.toString() != expectedSha256.toLowerCase()) {
        throw StateError('Download SHA-256 does not match the prepared OTA');
      }
      onVerify?.call();
      await _channel.invokeMethod<void>('finish', {'id': id});
      onProgress?.call(received);
    } catch (_) {
      // Complete an in-flight append before removing its pending Android row.
      try {
        await pendingWrite;
      } catch (_) {}
      await _channel.invokeMethod<void>(resumable ? 'pause' : 'cancel', {
        'id': id,
      });
      rethrow;
    }
  }
}
