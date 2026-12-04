import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:cy_shine_music/core/gateway/gateway_models.dart';
import 'package:cy_shine_music/core/storage/settings_store.dart';
import 'package:cy_shine_music/features/offline/offline_downloader.dart';
import 'package:cy_shine_music/features/offline/offline_models.dart';
import 'package:cy_shine_music/features/offline/offline_store.dart';

NasTrack _track(String id, {String title = '金石'}) => NasTrack(
  id: id,
  title: title,
  artist: '某歌手',
  album: '某专辑',
  duration: 245,
  ext: 'flac',
);

OfflineEntry _entry(String id) => OfflineEntry(
  source: 'nas',
  trackId: id,
  title: '金石',
  artist: '某歌手',
  album: '某专辑',
  ext: 'flac',
  relativePath: 'Offline/nas/$id.flac',
  bytes: 10 * 1024 * 1024,
  durationSec: 245,
  updatedAt: DateTime(2026, 12, 4).millisecondsSinceEpoch,
);

Future<ProviderContainer> _container() async {
  final prefs = await SharedPreferences.getInstance();
  final container = ProviderContainer(
    overrides: [sharedPreferencesProvider.overrideWithValue(prefs)],
  );
  addTearDown(container.dispose);
  return container;
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  test('入队会去重，已在手机上的不会再排', () async {
    final container = await _container();
    await container.read(offlineStoreProvider.notifier).upsert(_entry('1001'));
    final queue = container.read(offlineQueueProvider);

    queue.enqueue([_track('1001'), _track('1002'), _track('1002')]);

    // 1001 已有离线文件、1002 重复一次 → 只剩一首。
    expect(queue.pendingCount, 1);
    expect(queue.pending.single.id, '1002');
  });

  test('取队首后进入下载中，完成后队列清空', () async {
    final container = await _container();
    final queue = container.read(offlineQueueProvider);
    queue.enqueue([_track('1'), _track('2')]);

    final first = queue.takeNext()!;
    queue.markActive(first);
    expect(queue.isQueued(offlineKey('nas', '1')), isTrue);
    expect(queue.activeTitle, '金石');
    expect(queue.pendingCount, 1);

    queue.markDone(offlineKey('nas', '1'));
    final second = queue.takeNext()!;
    expect(second.id, '2');

    queue.markDone(offlineKey('nas', '2'));
    queue.markIdle();
    expect(queue.activeKey, isNull);
    expect(queue.pendingCount, 0);
    expect(queue.failedCount, 0);
  });

  test('失败项留在队列里可重试，再次入队会清掉失败标记', () async {
    final container = await _container();
    final queue = container.read(offlineQueueProvider);

    queue.markFailed(_track('9'), '网络中断');
    expect(queue.failedCount, 1);
    expect(queue.hasFailed(offlineKey('nas', '9')), isTrue);

    queue.enqueue([_track('9')]);
    expect(queue.hasFailed(offlineKey('nas', '9')), isFalse);
    expect(queue.pendingCount, 1);
  });

  test('取消排队不误伤其他曲目', () async {
    final container = await _container();
    final queue = container.read(offlineQueueProvider);
    queue.enqueue([_track('1'), _track('2'), _track('3')]);

    queue.removePending(offlineKey('nas', '2'));

    expect(queue.pending.map((t) => t.id), ['1', '3']);
  });
}
