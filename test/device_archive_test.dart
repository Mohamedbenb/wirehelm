import 'package:flutter_test/flutter_test.dart';
import 'package:remote_control/models/device.dart';
import 'package:remote_control/services/device_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'archived device is hidden from active lists and retains its entry',
    () async {
      SharedPreferences.setMockInitialValues({});
      final storage = DeviceStorage();
      const pc = Device(
        id: 'pc',
        name: 'Desktop',
        host: 'localhost',
        port: 22,
        username: 'test',
        shellStyle: 'windows',
        commands: [],
      );
      await storage.saveDevices([pc]);
      await storage.setArchived(pc.id, true);
      expect(await storage.loadDevices(), isEmpty);
      expect(
        (await storage.loadDevices(includeArchived: true)).single.toJson(),
        pc.toJson(),
      );
      await storage.setArchived(pc.id, false);
      expect((await storage.loadDevices()).single.toJson(), pc.toJson());
    },
  );
}
