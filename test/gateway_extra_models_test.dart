import 'package:cy_shine_music/core/gateway/gateway_models.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('GatewayContainerResult.fromJson', () {
    test('正常解析 accepted/skipped/total', () {
      final result = GatewayContainerResult.fromJson({
        'accepted': 12,
        'skipped': 3,
        'total': 15,
      });
      expect(result.accepted, 12);
      expect(result.skipped, 3);
      expect(result.total, 15);
    });

    // 网关老版本可能不回 total；用 accepted + skipped 兜底，
    // 免得界面上出现"提交了 0 首"。
    test('缺 total 时按 accepted + skipped 兜底', () {
      final result = GatewayContainerResult.fromJson({
        'accepted': 7,
        'skipped': 2,
      });
      expect(result.total, 9);
    });
  });

  group('GatewaySelfCheck.fromJson', () {
    test('解析每项结果并区分失败类型', () {
      final check = GatewaySelfCheck.fromJson({
        'status': 'degraded',
        'passed': 2,
        'total': 3,
        'results': [
          {'name': '搜索', 'pass': true, 'detail': '20 首，字段完整'},
          {
            'name': '榜单',
            'pass': false,
            'detail': '解析到 0 个平台分组（期望 ≥7）',
            'failure': 'structure',
          },
          {
            'name': '本地库',
            'pass': false,
            'detail': '请求失败',
            'failure': 'request',
          },
        ],
      });

      expect(check.status, 'degraded');
      expect(check.total, 3);
      expect(check.passed, 2);
      expect(check.allPassed, isFalse);
      expect(check.hasStructureFailure, isTrue);
      expect(check.results, hasLength(3));
      expect(check.results[1].isStructureFailure, isTrue);
      expect(check.results[2].isRequestFailure, isTrue);
      expect(check.results[0].isStructureFailure, isFalse);
    });

    test('全部通过时 allPassed 为 true', () {
      final check = GatewaySelfCheck.fromJson({
        'status': 'ok',
        'passed': 3,
        'total': 3,
        'results': [
          {'name': '搜索', 'pass': true, 'detail': ''},
          {'name': '榜单', 'pass': true, 'detail': ''},
          {'name': '本地库', 'pass': true, 'detail': ''},
        ],
      });
      expect(check.allPassed, isTrue);
      expect(check.hasStructureFailure, isFalse);
    });

    // results 缺失时不能崩，也不能把空结果当成"全部通过"。
    test('缺 results 时安全兜底', () {
      final check = GatewaySelfCheck.fromJson({'status': 'unknown'});
      expect(check.results, isEmpty);
      expect(check.allPassed, isFalse);
    });
  });

  group('NasCollection.fromJson', () {
    test('字段映射与空封面处理', () {
      final collection = NasCollection.fromJson({
        'id': '42',
        'name': '  我的收藏  ',
        'description': '手动导入',
        'cover': '',
        'kind': 'playlist',
        'source': 'netease',
        'trackCount': 18,
        'createdAt': '2026-01-02T03:04:05Z',
      });

      expect(collection.id, '42');
      expect(collection.name, '我的收藏');
      expect(collection.description, '手动导入');
      expect(collection.coverPath, isNull);
      expect(collection.kind, 'playlist');
      expect(collection.source, 'netease');
      expect(collection.trackCount, 18);
      expect(collection.createdAt, '2026-01-02T03:04:05Z');
    });
  });

  group('GatewayDownloadHistoryPage.fromJson', () {
    test('解析下载记录与分页', () {
      final page = GatewayDownloadHistoryPage.fromJson({
        'tasks': [
          {
            'id': 'r1',
            'title': ' 晚安 ',
            'artist': ' 张三 ',
            'status': 'success',
            'finishedAt': '2026-12-26T02:03:04Z',
          },
        ],
        'total': 42,
        'page': 2,
      });
      expect(page.tasks, hasLength(1));
      expect(page.tasks.single.id, 'r1');
      expect(page.tasks.single.title, '晚安');
      expect(page.tasks.single.artist, '张三');
      expect(page.tasks.single.status, 'success');
      expect(page.tasks.single.finishedAt, '2026-12-26T02:03:04Z');
      expect(page.total, 42);
      expect(page.page, 2);
    });

    test('缺 total 时按当前页条数兜底，缺字段不抛异常', () {
      final page = GatewayDownloadHistoryPage.fromJson({
        'tasks': [
          {'title': 'A'},
          {'title': 'B'},
        ],
      });
      expect(page.total, 2);
      expect(page.page, 1);
      expect(page.tasks[0].id, '');
      expect(page.tasks[0].artist, '');
      expect(page.tasks[0].finishedAt, '');
    });
  });
}
