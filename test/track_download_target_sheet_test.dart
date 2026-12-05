import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:cy_shine_music/core/api/dio_factory.dart';
import 'package:cy_shine_music/core/gateway/gateway_client.dart';
import 'package:cy_shine_music/core/gateway/gateway_config.dart';
import 'package:cy_shine_music/core/gateway/gateway_models.dart';
import 'package:cy_shine_music/core/gateway/nas_library_controller.dart';
import 'package:cy_shine_music/core/gateway/nas_library_index.dart';
import 'package:cy_shine_music/core/models/enums.dart';
import 'package:cy_shine_music/core/models/music_info.dart';
import 'package:cy_shine_music/features/downloads/track_download_target_sheet.dart';

void main() {
  testWidgets('已配网关时下载按钮问「NAS / 手机」两个去处', (tester) async {
    await tester.pumpWidget(_app(_music('夜曲', '周杰伦', '3:45'), seed: const []));
    // 索引是异步加载的，等它落地后再点下载。
    await tester.pump();

    await tester.tap(find.text('下载'));
    await tester.pumpAndSettle();

    expect(find.text('存到 NAS'), findsOneWidget);
    expect(find.text('存到手机'), findsOneWidget);
    expect(
      tester
          .widget<ListTile>(
            find.byKey(const ValueKey('track-download-target-nas')),
          )
          .enabled,
      isTrue,
    );
  });

  testWidgets('NAS 库里已有的歌：NAS 一项置灰并说明原因', (tester) async {
    await tester.pumpWidget(
      _app(
        _music('夜曲', '周杰伦', '3:45'),
        seed: [
          const NasTrack(
            id: 'local-1',
            title: '夜曲',
            artist: '周杰伦',
            album: '十一月的萧邦',
            duration: 225,
          ),
        ],
      ),
    );
    await tester.pump();

    await tester.tap(find.text('下载'));
    await tester.pumpAndSettle();

    expect(find.text('已在 NAS 音乐库'), findsOneWidget);
    expect(find.text('存到 NAS'), findsNothing);
    expect(
      tester
          .widget<ListTile>(
            find.byKey(const ValueKey('track-download-target-nas')),
          )
          .enabled,
      isFalse,
    );
    // 手机始终可用。
    expect(
      tester
          .widget<ListTile>(
            find.byKey(const ValueKey('track-download-target-phone')),
          )
          .enabled,
      isTrue,
    );
  });
}

Widget _app(MusicInfo music, {required List<NasTrack> seed}) {
  return ProviderScope(
    overrides: [
      gatewayClientProvider.overrideWithValue(
        GatewayClient(
          const GatewayConfig(baseUrl: 'https://gateway.test', token: 'token'),
          // 测试环境没有原生适配器所需的平台通道；这里不会真的发请求。
          adapterMode: NetworkAdapterMode.io,
        ),
      ),
      nasLibraryProvider.overrideWith(() => _SeededNasLibraryController(seed)),
    ],
    child: MaterialApp(
      home: Builder(
        builder: (context) => Scaffold(
          body: Consumer(
            builder: (context, ref, _) {
              // 真实页面里歌单/搜索列表会 watch 索引，这里模拟同样的时机：
              // 进页面前索引已经在加载，点下载时才有结论可用。
              ref.watch(nasLibraryProvider);
              return FilledButton(
                onPressed: () =>
                    showTrackDownloadTargetSheet(context, ref, music),
                child: const Text('下载'),
              );
            },
          ),
        ),
      ),
    ),
  );
}

class _SeededNasLibraryController extends NasLibraryController {
  _SeededNasLibraryController(this.seed);

  final List<NasTrack> seed;

  @override
  Future<NasLibraryIndex?> build() async => NasLibraryIndex.fromTracks(seed);
}

MusicInfo _music(String name, String singer, String interval) => MusicInfo(
  id: '$name-$singer',
  name: name,
  singer: singer,
  source: MusicSource.wy,
  interval: interval,
  meta: const MusicMeta(songId: '', albumName: '', qualitys: [], raw: {}),
  raw: const {},
);
