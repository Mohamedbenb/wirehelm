import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import '../models/device.dart';
import '../ssh/ssh_session.dart';

enum SshBiometricPurpose {
  administrator(
    'wirehelm_pc_admin_v1',
    'PC administrator password',
    'Approve password access for',
  ),
  firefoxBackup(
    'wirehelm_firefox_tabs_v1',
    'Private Firefox tabs',
    'Approve backup key access for',
  );

  const SshBiometricPurpose(this.namespace, this.title, this.subtitlePrefix);
  final String namespace;
  final String title;
  final String subtitlePrefix;
}

class SshBiometricSecret {
  static const _desktopUnlock = MethodChannel('remote_control/desktop_unlock');
  static const _options = AndroidOptions.biometric(
    enforceBiometrics: true,
    requireBiometricsPerOperation: true,
    biometricType: AndroidBiometricType.strongBiometricOnly,
    migrateOnAlgorithmChange: false,
  );

  final String _key;
  final FlutterSecureStorage _storage;

  SshBiometricSecret._(
    String deviceId,
    String name,
    this._key,
    SshBiometricPurpose purpose,
  ) : _storage = FlutterSecureStorage(
        aOptions: _options.copyWith(
          storageNamespace: '${purpose.namespace}_${_digest(deviceId)}',
          biometricPromptTitle: purpose.title,
          biometricPromptSubtitle: '${purpose.subtitlePrefix} $name',
        ),
      );

  static String _digest(String value) =>
      sha256.convert(utf8.encode(value)).toString();

  static String? _binding(String deviceId, SshSession session) {
    final host = session.hostKeyIdentity;
    final username = session.authenticatedUsername;
    if (!session.isConnected ||
        session.deviceId != deviceId ||
        host == null ||
        host.isEmpty ||
        username == null ||
        username.isEmpty) {
      return null;
    }
    return _digest(jsonEncode([deviceId, host, username]));
  }

  static Future<SshBiometricSecret?> forSession(
    Device device,
    SshSession session, {
    required SshBiometricPurpose purpose,
    Future<bool?> Function()? biometricsAvailable,
  }) => forAccount(
    session,
    deviceId: device.id,
    deviceName: device.name,
    purpose: purpose,
    biometricsAvailable: biometricsAvailable,
  );

  static Future<SshBiometricSecret?> forAccount(
    SshSession session, {
    required String deviceId,
    required String deviceName,
    required SshBiometricPurpose purpose,
    Future<bool?> Function()? biometricsAvailable,
  }) async {
    final binding = _binding(deviceId, session);
    if (binding == null) return null;
    final bool? available;
    try {
      available =
          await (biometricsAvailable?.call() ??
              _desktopUnlock.invokeMethod<bool>('strongBiometricsAvailable'));
    } on MissingPluginException {
      return null;
    }
    if (available != true || binding != _binding(deviceId, session)) {
      return null;
    }
    return SshBiometricSecret._(deviceId, deviceName, binding, purpose);
  }

  bool matches(Device device, SshSession session) =>
      matchesAccount(device.id, session);

  bool matchesAccount(String deviceId, SshSession session) =>
      _key == _binding(deviceId, session);

  Future<bool> exists() => _storage.containsKey(key: _key);
  Future<String?> read() => _storage.read(key: _key);
  Future<void> save(String value) => _storage.write(key: _key, value: value);
  Future<void> forget() => _storage.delete(key: _key);
}
