import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:remote_control/services/download_store.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('remote_control/downloads');
  final methods = <String>[];
  final data = Uint8List.fromList([1, 2, 3]);
  final checksum = sha256.convert(data).toString();

  setUp(() {
    methods.clear();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          methods.add(call.method);
          return switch (call.method) {
            'begin' => 'transfer',
            'beginResume' => {'id': 'transfer', 'offset': 2},
            _ => null,
          };
        });
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
  });

  test('the prepared OTA is published after its checksum matches', () async {
    await DownloadStore.save(
      'ota.zip',
      Stream.value(data),
      expectedBytes: data.length,
      expectedSha256: checksum,
    );
    expect(methods, ['begin', 'append', 'finish']);
  });

  test(
    'OTA reads begin at the persisted offset and report total bytes',
    () async {
      final progress = <int>[];
      await DownloadStore.saveResumable(
        'ota.zip',
        (offset) {
          expect(offset, 2);
          return Stream.value(Uint8List.sublistView(data, offset));
        },
        size: data.length,
        sha256: checksum,
        onProgress: progress.add,
      );
      expect(methods, ['beginResume', 'append', 'finish']);
      expect(progress.first, 2);
      expect(progress.last, 3);
    },
  );

  test('a failed resumed stream keeps its partial download', () async {
    await expectLater(
      DownloadStore.saveResumable(
        'ota.zip',
        (_) => Stream.error(StateError('Connection lost')),
        size: data.length,
        sha256: checksum,
      ),
      throwsStateError,
    );
    expect(methods, ['beginResume', 'pause']);
  });

  test(
    'an incomplete or mismatched OTA is cancelled before publishing',
    () async {
      await expectLater(
        DownloadStore.save('ota.zip', Stream.value(data), expectedBytes: 4),
        throwsStateError,
      );
      expect(methods, ['begin', 'append', 'cancel']);
      methods.clear();
      await expectLater(
        DownloadStore.save(
          'ota.zip',
          Stream.value(data),
          expectedSha256: '0' * 64,
        ),
        throwsStateError,
      );
      expect(methods, ['begin', 'append', 'cancel']);
    },
  );
}
