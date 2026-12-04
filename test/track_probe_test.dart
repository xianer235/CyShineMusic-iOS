import 'package:flutter_test/flutter_test.dart';

import 'package:cy_shine_music/core/gateway/gateway_models.dart';
import 'package:cy_shine_music/core/gateway/track_probe.dart';
import 'package:cy_shine_music/core/gateway/track_probe_controller.dart';

GatewayTrack _track({String source = 'netease', String id = 'a1'}) {
  return GatewayTrack(
    id: id,
    source: source,
    title: '晴天',
    artist: '周杰伦',
    album: '叶惠美',
    duration: 269,
  );
}

void main() {
  group('探测 key 与播放队列对齐', () {
    test('网关平台代码翻译成 App 的队列 id', () {
      // 播放队列里远程项的 id 是 <音源 code>:<歌曲 id>:remote，
      // 探测结果必须用同一套，播放器才能直接拿它跳过。
      expect(gatewayTrackProbeKey(_track()), 'wy:a1:remote');
      expect(
        gatewayTrackProbeKey(_track(source: 'qq', id: 'x9')),
        'tx:x9:remote',
      );
      expect(
        gatewayTrackProbeKey(_track(source: 'kugou', id: 'h1')),
        'kg:h1:remote',
      );
    });

    test('未知平台不探测', () {
      expect(gatewayTrackProbeKey(_track(source: 'unknown-platform')), isNull);
    });

    test('没有 id 不探测', () {
      expect(gatewayTrackProbeKey(_track(id: '  ')), isNull);
    });
  });

  group('探测结果解析', () {
    test('三态映射，未知值一律按 unknown 处理', () {
      expect(
        TrackProbeResult.fromJson({'state': 'ok'}).state,
        TrackProbeState.ok,
      );
      expect(
        TrackProbeResult.fromJson({'state': 'dead', 'reason': 'not_found'}),
        isA<TrackProbeResult>()
            .having((r) => r.isDead, 'isDead', isTrue)
            .having((r) => r.reason, 'reason', 'not_found'),
      );
      expect(
        TrackProbeResult.fromJson({'state': 'unknown'}).state,
        TrackProbeState.unknown,
      );
      // 网关将来新增状态时，旧 App 不能把它当 dead——那会误标不能播。
      expect(
        TrackProbeResult.fromJson({'state': 'something_new'}).state,
        TrackProbeState.unknown,
      );
    });

    test('换源信息保留下来', () {
      final result = TrackProbeResult.fromJson({
        'state': 'ok',
        'bitrate': '320 kbps',
        'switchedFrom': 'netease',
      });
      expect(result.isOk, isTrue);
      expect(result.bitrate, '320 kbps');
      expect(result.switchedFrom, 'netease');
    });
  });
}
