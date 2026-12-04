import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:cy_shine_music/core/storage/failed_track_store.dart';

const String _kStorageKey = 'gateway_failed_tracks_v1';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() => SharedPreferences.setMockInitialValues({}));

  test('24 小时内失败过会被拦截，之后可以重试', () async {
    var now = DateTime(2026, 1, 1, 12);
    final prefs = await SharedPreferences.getInstance();
    final store = FailedTrackStore(prefs, clock: () => now);

    await store.markFailed('a', reason: '解析直链失败');
    expect(await store.isBlocked('a'), isTrue);
    expect(await store.isBlocked('b'), isFalse);

    // 23:59:59 仍然在有效期内
    now = now.add(const Duration(hours: 23, minutes: 59, seconds: 59));
    expect(await store.isBlocked('a'), isTrue);

    // 满 24 小时即过期
    now = now.add(const Duration(seconds: 1));
    expect(await store.isBlocked('a'), isFalse);
  });

  test('读取时顺手清理过期项，存储不会无限增长', () async {
    var now = DateTime(2026, 1, 1, 12);
    final prefs = await SharedPreferences.getInstance();
    final store = FailedTrackStore(prefs, clock: () => now);

    await store.markFailed('a');
    expect(prefs.getString(_kStorageKey), isNotNull);

    now = now.add(const Duration(hours: 25));
    // 只是读，不需要显式 clearExpired；读的时候就应该把过期项写掉。
    expect(await store.isBlocked('a'), isFalse);
    expect(prefs.getString(_kStorageKey), isNull);
  });

  test('重复失败刷新时间，相当于重新等 24 小时', () async {
    var now = DateTime(2026, 1, 1, 12);
    final prefs = await SharedPreferences.getInstance();
    final store = FailedTrackStore(prefs, clock: () => now);

    await store.markFailed('a');
    now = now.add(const Duration(hours: 20));
    await store.markFailed('a');
    now = now.add(const Duration(hours: 20));

    // 距第一次失败已 40 小时，但距最后一次只有 20 小时。
    expect(await store.isBlocked('a'), isTrue);
  });

  test('黑名单最多 200 条，超出时丢掉最旧的', () async {
    var now = DateTime(2026, 1, 1, 12);
    final prefs = await SharedPreferences.getInstance();
    final store = FailedTrackStore(prefs, clock: () => now);

    for (var i = 0; i < kFailedTrackLimit + 5; i++) {
      await store.markFailed('$i');
      now = now.add(const Duration(seconds: 1));
    }

    expect(await store.isBlocked('0'), isFalse);
    expect(await store.isBlocked('4'), isFalse);
    expect(await store.isBlocked('5'), isTrue);
    expect(await store.isBlocked('${kFailedTrackLimit + 4}'), isTrue);
  });

  test('clearExpired 与 clear 都能清空记录', () async {
    var now = DateTime(2026, 1, 1, 12);
    final prefs = await SharedPreferences.getInstance();
    final store = FailedTrackStore(prefs, clock: () => now);

    await store.markFailed('a');
    await store.markFailed('b');
    now = now.add(const Duration(hours: 25));

    await store.clearExpired();
    expect(prefs.getString(_kStorageKey), isNull);

    await store.markFailed('c');
    await store.clear();
    expect(prefs.getString(_kStorageKey), isNull);
    expect(await store.isBlocked('c'), isFalse);
  });

  test('系统时钟回拨时不会留下永不过期的记录', () async {
    var now = DateTime(2026, 1, 2, 12);
    final prefs = await SharedPreferences.getInstance();
    final store = FailedTrackStore(prefs, clock: () => now);

    await store.markFailed('a');
    now = DateTime(2026, 1, 1, 12);

    expect(await store.isBlocked('a'), isFalse);
  });

  test('批量标记一次写入，全部生效', () async {
    final now = DateTime(2026, 1, 1, 12);
    final prefs = await SharedPreferences.getInstance();
    final store = FailedTrackStore(prefs, clock: () => now);

    await store.markAllFailed([
      'wy:1:remote',
      'qq:2:remote',
      '  ',
      'wy:1:remote',
    ], reason: 'probe');

    expect(await store.isBlocked('wy:1:remote'), isTrue);
    expect(await store.isBlocked('qq:2:remote'), isTrue);
    expect(await store.isBlocked('kugou:3:remote'), isFalse);

    final blocked = await store.blockedIds();
    // 空串与重复项都不该进名单。
    expect(blocked, {'wy:1:remote', 'qq:2:remote'});
  });

  test('批量标记空集合不写盘', () async {
    final prefs = await SharedPreferences.getInstance();
    final store = FailedTrackStore(prefs, clock: () => DateTime(2026, 1, 1));

    await store.markAllFailed(const []);
    expect(prefs.getString(_kStorageKey), isNull);
  });
}
