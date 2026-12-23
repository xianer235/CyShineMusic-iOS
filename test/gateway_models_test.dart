import 'package:cy_shine_music/core/gateway/gateway_config.dart';
import 'package:cy_shine_music/core/gateway/gateway_models.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('normalizeGatewayBaseUrl', () {
    test('缺协议时补 https', () {
      expect(
        normalizeGatewayBaseUrl('mapi.shuxian.fun'),
        'https://mapi.shuxian.fun',
      );
    });

    test('去掉末尾斜杠', () {
      expect(
        normalizeGatewayBaseUrl('https://mapi.shuxian.fun///'),
        'https://mapi.shuxian.fun',
      );
    });

    // 用户常常直接从自检页复制地址，路径部分要丢掉，
    // 否则会拼出 https://host/player/api/library/tracks 这种必然 404 的地址。
    test('丢掉路径部分', () {
      expect(
        normalizeGatewayBaseUrl('https://mapi.shuxian.fun/player'),
        'https://mapi.shuxian.fun',
      );
    });

    test('保留端口', () {
      expect(
        normalizeGatewayBaseUrl('http://192.168.1.9:8090'),
        'http://192.168.1.9:8090',
      );
    });

    // 自建网关常见形态：IP:端口 的 http 服务。没写协议时不能补 https。
    test('缺协议时 IP 或自定义端口按 http', () {
      expect(
        normalizeGatewayBaseUrl('8.137.32.11:8090/player'),
        'http://8.137.32.11:8090',
      );
      expect(
        normalizeGatewayBaseUrl('192.168.1.9'),
        'http://192.168.1.9',
      );
      expect(
        normalizeGatewayBaseUrl('mapi.example.com:8090'),
        'http://mapi.example.com:8090',
      );
      expect(
        normalizeGatewayBaseUrl('mapi.example.com:443'),
        'https://mapi.example.com',
      );
    });

    test('前后空格不影响结果', () {
      expect(
        normalizeGatewayBaseUrl('  https://a.example.com  '),
        'https://a.example.com',
      );
    });

    test('空串与非法协议报错', () {
      expect(
        () => normalizeGatewayBaseUrl('   '),
        throwsA(isA<FormatException>()),
      );
      expect(
        () => normalizeGatewayBaseUrl('ftp://a.example.com'),
        throwsA(isA<FormatException>()),
      );
    });
  });

  group('NasTrack.fromJson', () {
    test('字段映射与时长格式', () {
      final track = NasTrack.fromJson({
        'id': 'abc',
        'title': '晚安',
        'artist': '张三',
        'album': '夜行',
        'duration': 245,
        'cover': '/api/cover?url=https%3A%2F%2Fx',
        'ext': 'flac',
        'size': 11570217,
        'extra': {'bitrate': '320k'},
      });

      expect(track.title, '晚安');
      expect(track.intervalLabel, '4:05');
      expect(track.coverPath, startsWith('/api/cover?'));
      expect(track.extra['bitrate'], '320k');
      expect(track.displayArtist, '张三');
    });

    test('空封面给 null，界面才好走占位图', () {
      final track = NasTrack.fromJson({'id': 'x', 'title': 't', 'cover': '  '});
      expect(track.coverPath, isNull);
    });

    test('缺字段不抛异常', () {
      final track = NasTrack.fromJson({'id': 'x'});
      expect(track.title, '');
      expect(track.duration, 0);
      expect(track.intervalLabel, isNull);
      expect(track.displayArtist, '未知歌手');
    });

    test('duration 为字符串时也能解析（上游历史包袱）', () {
      final track = NasTrack.fromJson({'id': 'x', 'duration': '128'});
      expect(track.duration, 128);
      expect(track.intervalLabel, '2:08');
    });

    // 「添加时间」排序用 modified_at；旧网关不返回该字段，必须安静地给 null。
    test('modified_at 映射到 modifiedAt，缺字段/空串为 null', () {
      expect(
        NasTrack.fromJson({
          'id': 'x',
          'modified_at': '2026-12-01 10:00:00',
        }).modifiedAt,
        '2026-12-01 10:00:00',
      );
      expect(NasTrack.fromJson({'id': 'x'}).modifiedAt, isNull);
      expect(
        NasTrack.fromJson({'id': 'x', 'modified_at': '  '}).modifiedAt,
        isNull,
      );
    });
  });

  group('NasTrackPage.fromJson', () {
    test('解析分页字段', () {
      final page = NasTrackPage.fromJson({
        'tracks': [
          {'id': 'a', 'title': 'A'},
          {'id': 'b', 'title': 'B'},
        ],
        'total': 1128,
        'offset': 0,
        'limit': 100,
        'hasMore': true,
      });
      expect(page.tracks.length, 2);
      expect(page.total, 1128);
      expect(page.hasMore, isTrue);
    });

    test('tracks 非列表时当空处理', () {
      final page = NasTrackPage.fromJson({'tracks': null, 'total': 0});
      expect(page.tracks, isEmpty);
    });
  });

  group('GatewayHealth', () {
    GatewayHealth parse(Map<String, dynamic> upstream) =>
        GatewayHealth.fromJson({
          'status': 'ok',
          'version': '0.2.1',
          'upstream': upstream,
        });

    test('只有三项都正常才算健康', () {
      expect(
        parse({
          'reachable': true,
          'auth': {'valid': true},
        }).isHealthy,
        isTrue,
      );
      expect(
        parse({
          'reachable': true,
          'auth': {'valid': false},
        }).isHealthy,
        isFalse,
      );
      expect(
        parse({
          'reachable': false,
          'auth': {'valid': false},
        }).isHealthy,
        isFalse,
      );
    });

    test('缺字段时降级为不健康而不是抛异常', () {
      final health = GatewayHealth.fromJson({});
      expect(health.isHealthy, isFalse);
      expect(health.version, '');
    });
  });
}
