import 'package:flutter_test/flutter_test.dart';
import 'package:jellyflix/services/database_service.dart';
import 'package:jellyflix/services/device_info_service.dart';

class _MemoryDb implements DatabaseService {
  final values = <String, dynamic>{};

  @override
  dynamic get(String key) => values[key];

  @override
  Future<void> put(String key, dynamic value) async => values[key] = value;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  setUp(DeviceInfoService.resetCache);

  test('generates an id once and persists it', () async {
    final db = _MemoryDb();
    final id = await DeviceInfoService(settings: db).getDeviceId();
    expect(id, isNotEmpty);
    expect(db.values[DeviceInfoService.deviceIdKey], id);

    DeviceInfoService.resetCache();
    expect(await DeviceInfoService(settings: db).getDeviceId(), id);
  });

  test('different installs get different ids', () async {
    final a = await DeviceInfoService(settings: _MemoryDb()).getDeviceId();
    DeviceInfoService.resetCache();
    final b = await DeviceInfoService(settings: _MemoryDb()).getDeviceId();
    expect(a, isNot(b));
  });
}
