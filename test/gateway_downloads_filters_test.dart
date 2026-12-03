import 'package:cy_shine_music/features/gateway/gateway_downloads_page.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('downloadBucketOf', () {
    test('进行中的各种写法都归到一个桶', () {
      for (final status in [
        'pending',
        'queued',
        'waiting',
        'downloading',
        'running',
      ]) {
        expect(
          downloadBucketOf(status),
          DownloadBucket.running,
          reason: status,
        );
      }
    });

    test('已完成 / 已存在归到已完成', () {
      for (final status in [
        'completed',
        'complete',
        'success',
        'skipped',
        'existing',
      ]) {
        expect(
          downloadBucketOf(status),
          DownloadBucket.completed,
          reason: status,
        );
      }
    });

    test('失败与取消归到失败，未知状态不进任何桶', () {
      expect(downloadBucketOf('failed'), DownloadBucket.failed);
      expect(downloadBucketOf('ERROR'), DownloadBucket.failed);
      expect(downloadBucketOf('cancelled'), DownloadBucket.failed);
      expect(downloadBucketOf('mystery-state'), isNull);
      expect(downloadBucketOf(''), isNull);
    });
  });

  group('downloadFailureHint', () {
    test('磁盘空间不足优先于其他关键字', () {
      expect(downloadFailureHint('No space left on device, url=...'), '磁盘空间不足');
    });

    test('登录失效', () {
      expect(downloadFailureHint('login required: 401'), '登录失效');
      expect(downloadFailureHint('cookie 已过期'), '登录失效');
    });

    test('已存在或跳过', () {
      expect(downloadFailureHint('file already exists'), '已存在，已跳过');
      expect(downloadFailureHint('重复曲目'), '已存在，已跳过');
    });

    test('取不到音源', () {
      expect(downloadFailureHint('no playable url returned'), '取不到音源');
      expect(downloadFailureHint('版权受限'), '取不到音源');
    });

    test('归不出来时返回 null，不猜原因', () {
      expect(downloadFailureHint('boom'), isNull);
      expect(downloadFailureHint(''), isNull);
      expect(downloadFailureHint(null), isNull);
    });
  });

  group('downloadStatusLabel', () {
    test('取消与跳过有专门文案', () {
      expect(downloadStatusLabel('cancelled'), '已取消');
      expect(downloadStatusLabel('skipped'), '已存在');
    });

    test('未知状态原样返回，空串显示未知', () {
      expect(downloadStatusLabel('throttled'), 'throttled');
      expect(downloadStatusLabel(''), '未知');
    });
  });
}
