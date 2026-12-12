import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import '../models/device.dart';

class DeviceStorage {
  static const _storageKey = 'devices';
  static const _archiveKey = 'archived_device_ids';

  Future<Set<String>> archivedIds() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.reload();
    return prefs.getStringList(_archiveKey)?.toSet() ?? {};
  }

  Future<void> setArchived(String id, bool archived) async {
    final prefs = await SharedPreferences.getInstance();
    final ids = await archivedIds();
    if (archived) {
      ids.add(id);
    } else {
      ids.remove(id);
    }
    if (!await prefs.setStringList(_archiveKey, ids.toList())) {
      throw StateError('Could not save the device archive.');
    }
  }

  Future<List<Device>> loadDevices({bool includeArchived = false}) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.reload();
    final raw = prefs.getString(_storageKey);
    if (raw == null) return [];
    final archived = includeArchived
        ? <String>{}
        : prefs.getStringList(_archiveKey)?.toSet() ?? {};
    return [
      for (final item in jsonDecode(raw) as List)
        if (!archived.contains(item['id']))
          Device.fromJson(Map<String, dynamic>.from(item)),
    ];
  }

  Future<void> saveDevices(List<Device> devices) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(
      _storageKey,
      jsonEncode(devices.map((d) => d.toJson()).toList()),
    );
  }
}
