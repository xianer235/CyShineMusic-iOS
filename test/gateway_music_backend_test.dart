import 'package:flutter_test/flutter_test.dart';

import 'package:cy_shine_music/core/api/gateway_music_backend.dart';
import 'package:cy_shine_music/core/api/music_backend.dart';
import 'package:cy_shine_music/core/gateway/gateway_client.dart';
import 'package:cy_shine_music/core/gateway/gateway_config.dart';
import 'package:cy_shine_music/core/gateway/gateway_models.dart';
import 'package:cy_shine_music/core/models/enums.dart';
import 'package:cy_shine_music/core/models/music_info.dart';

const _config = GatewayConfig(baseUrl: 'https://gw.test', token: 'token');

GatewayTrack _track({
  String id = 's1',
  String source = 'netease',
  String title = '晴天',
  String artist = '周杰伦',
  int duration = 269,
  String? cover = '/api/cover?url=https%3A%2F%2Fimg.test%2Fa.jpg',
}) {
  return GatewayTrack(
    id: id,
    source: source,
    title: title,
    artist: artist,
    album: '叶惠美',
    duration: duration,
    coverPath: cover,
    bitrate: '320',
    extra: const <String, dynamic>{'mid': 'abc'},
  );
}

GatewayTrackPage _page(
  List<GatewayTrack> songs, {
  int total = 1,
  int page = 1,
  int pageSize = 30,
  int totalPages = 1,
  String name = '',
  String? cover,
}) {
  return GatewayTrackPage(
    songs: songs,
    total: total,
    page: page,
    pageSize: pageSize,
    totalPages: totalPages,
    name: name,
    coverPath: cover,
  );
}

class _FakeClient implements GatewayClient {
  _FakeClient({this.failure});

  final GatewayException? failure;
  GatewayTrackPage searchResult = _page([_track()]);
  GatewayTrackPage toplistResult = _page([_track()]);
  GatewayTrackPage playlistResult = _page([_track()]);
  List<GatewayToplistGroup> groups = const <GatewayToplistGroup>[];
  String? lyricText;

  List<String>? lastSearchSources;
  int? lastSearchPage;
  int? lastSearchPageSize;
  String? lastToplistId;
  String? lastPlaylistId;

  @override
  GatewayConfig get config => _config;

  @override
  String get baseUrl => _config.baseUrl;

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnsupportedError('测试里没有实现 ${invocation.memberName}');

  @override
  Future<GatewayTrackPage> searchPage({
    required String query,
    String type = 'song',
    List<String> sources = const [],
    int page = 1,
    int? pageSize,
  }) async {
    if (failure != null) throw failure!;
    lastSearchSources = sources;
    lastSearchPage = page;
    lastSearchPageSize = pageSize;
    return searchResult;
  }

  @override
  Future<List<GatewayToplistGroup>> toplists() async {
    if (failure != null) throw failure!;
    return groups;
  }

  @override
  Future<GatewayTrackPage> toplistDetail({
    required String source,
    required String id,
    String? name,
    int page = 1,
    int? pageSize,
  }) async {
    if (failure != null) throw failure!;
    lastToplistId = id;
    return toplistResult;
  }

  @override
  Future<GatewayTrackPage> playlistDetail({
    required String source,
    required String id,
    String? name,
    int page = 1,
    int? pageSize,
  }) async {
    if (failure != null) throw failure!;
    lastPlaylistId = id;
    return playlistResult;
  }

  @override
  Future<String?> lyric({
    required String source,
    required String id,
    String? name,
    String? artist,
    String? album,
    int? duration,
    Map<String, dynamic>? extra,
  }) async {
    if (failure != null) throw failure!;
    return lyricText;
  }
}

GatewayMusicBackend _backend(
  _FakeClient client, {
  Set<MusicSource> enabled = const {
    MusicSource.kw,
    MusicSource.kg,
    MusicSource.tx,
    MusicSource.wy,
  },
}) {
  return GatewayMusicBackend(
    client: client,
    enabledSearchSources: enabled,
    searchSourceOrder: const [
      MusicSource.wy,
      MusicSource.tx,
      MusicSource.kg,
      MusicSource.kw,
      MusicSource.mg,
    ],
  );
}

void main() {
  test('搜索：全部来源按启用顺序展开，分页与 extra 原样带回', () async {
    final client = _FakeClient()
      ..searchResult = _page(
        [_track(), _track(id: 's2', source: 'qq', title: '稻香')],
        total: 42,
        page: 2,
        pageSize: 30,
        totalPages: 2,
      );

    final result = await _backend(client).searchMusic(
      keyword: '周杰伦',
      source: MusicSource.all,
      page: 2,
      limit: 30,
    );

    // mg 没启用，不参与搜索。
    expect(client.lastSearchSources, ['netease', 'qq', 'kugou', 'kuwo']);
    expect(client.lastSearchPage, 2);
    expect(client.lastSearchPageSize, 30);
    expect(result.total, 42);
    expect(result.allPage, 2);
    expect(result.list.length, 2);
    expect(result.list[1].source, MusicSource.tx);

    // 播放要用 extra；封面要能被列表直接显示（签名后的绝对地址）。
    final first = result.list.first;
    expect(first.raw['extra'], {'mid': 'abc'});
    expect(first.meta.albumName, '叶惠美');
    expect(first.meta.picUrl, startsWith('https://gw.test/api/cover'));
    expect(first.meta.picUrl, contains('tk='));
  });

  test('搜索：单源请求只带一个 source', () async {
    final client = _FakeClient();
    await _backend(client).searchMusic(
      keyword: '晴天',
      source: MusicSource.wy,
    );
    expect(client.lastSearchSources, ['netease']);
  });

  test('搜索：未启用的单源直接返回空，不发请求', () async {
    final client = _FakeClient();
    final result = await _backend(client).searchMusic(
      keyword: '晴天',
      source: MusicSource.mg,
    );
    expect(result.list, isEmpty);
    expect(client.lastSearchSources, isNull);
  });

  test('歌单：ID 交给网关取曲目，缺名称时用平台名兜底', () async {
    final client = _FakeClient()
      ..playlistResult = _page(
        [_track()],
        total: 34,
        name: '',
        cover: '/api/cover?url=https%3A%2F%2Fimg.test%2Fp.jpg',
      );

    final playlist = await _backend(
      client,
    ).parsePlaylist(input: '123456', source: MusicSource.wy);

    expect(client.lastPlaylistId, '123456');
    expect(playlist.tracks.length, 1);
    expect(playlist.name, '网易云歌单');
    expect(playlist.totalTracks, 34);
    expect(playlist.coverUrl, startsWith('https://gw.test/api/cover'));
  });

  test('榜单：只取对应平台分组，boardId 用上游 id', () async {
    final client = _FakeClient()
      ..groups = const [
        GatewayToplistGroup(
          source: 'qq',
          name: 'QQ',
          items: [
            GatewayToplistItem(
              id: '26',
              source: 'qq',
              name: '热歌榜',
              coverPath: '/api/cover?url=https%3A%2F%2Fimg.test%2Fb.jpg',
            ),
          ],
        ),
        GatewayToplistGroup(
          source: 'netease',
          name: '网易云',
          items: [
            GatewayToplistItem(
              id: '19723756',
              source: 'netease',
              name: '飙升榜',
            ),
          ],
        ),
      ];

    final boards = await _backend(client).getLeaderboards(MusicSource.wy);

    expect(boards.length, 1);
    expect(boards.first.boardId, '19723756');
    expect(boards.first.id, 'wy__19723756');
    expect(boards.first.name, '飙升榜');
  });

  test('歌词：网关明确没有歌词时返回空串而不是报错', () async {
    final client = _FakeClient()..lyricText = null;
    final info = await _backend(
      client,
    ).getLyric(musicInfo: _musicInfo());
    expect(info.isEmpty, isTrue);
  });

  test('网关错误翻成人话，不把内部类名抛给界面', () async {
    final client = _FakeClient(
      failure: const GatewayException(
        GatewayErrorKind.network,
        '连不上网关，检查地址是否写对、隧道是否在线',
      ),
    );

    expect(
      () => _backend(client).searchMusic(keyword: '晴天', source: MusicSource.wy),
      throwsA(
        isA<MusicBackendException>().having(
          (e) => e.toString(),
          'message',
          '连不上网关，检查地址是否写对、隧道是否在线',
        ),
      ),
    );
  });
}

MusicInfo _musicInfo() {
  return const MusicInfo(
    id: 's1',
    name: '晴天',
    singer: '周杰伦',
    source: MusicSource.wy,
    interval: '4:29',
    meta: MusicMeta(
      songId: 's1',
      albumName: '叶惠美',
      qualitys: [QualityOption(type: Quality.k320)],
      raw: <String, dynamic>{},
    ),
    raw: <String, dynamic>{},
  );
}
