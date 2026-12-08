import '../models/enums.dart';
import '../models/music_info.dart';
import 'gateway_models.dart';

/// 网关（music-dl）的平台代码与 App 的平台枚举互相翻译。
///
/// 两套代码不同名（`netease` / `wy`），网关和 App 各自保留自己的叫法，
/// 只在边界上翻译一次，避免任何一侧为了对齐而改名。
///
/// 放在 `core/gateway` 而不是 features：数据层（`GatewayMusicBackend`）
/// 需要它，而 core 不能反向依赖 features。

MusicSource? musicSourceFromGateway(String source) {
  return switch (source.trim().toLowerCase()) {
    'netease' => MusicSource.wy,
    'qq' => MusicSource.tx,
    'kugou' => MusicSource.kg,
    'kuwo' => MusicSource.kw,
    'migu' => MusicSource.mg,
    'local' || 'nas' => MusicSource.nas,
    _ => null,
  };
}

String gatewaySourceCode(MusicSource source) {
  return switch (source) {
    MusicSource.wy => 'netease',
    MusicSource.tx => 'qq',
    MusicSource.kg => 'kugou',
    MusicSource.kw => 'kuwo',
    MusicSource.mg => 'migu',
    MusicSource.nas => 'local',
    _ => source.code,
  };
}

/// 网关只给码率数字（`320` / `128`）或格式名，音质按它推断。
///
/// 这里不做降级判断：真实可用音质由网关播放时预检决定，
/// 这只是给播放器的「音质」标签一个合理初值。
Quality qualityFromGatewayBitrate(String? bitrate) {
  final value = (bitrate ?? '').toLowerCase();
  if (value.contains('flac') || value.contains('lossless')) return Quality.flac;
  if (value.contains('ape')) return Quality.ape;
  if (value.contains('wav')) return Quality.wav;
  if (value.contains('192')) return Quality.k192;
  if (value.contains('128')) return Quality.k128;
  // 缺省按 320 处理：主流平台搜索页给出的多半是最高音质。
  return Quality.k320;
}

/// 把网关的本地库曲目翻译成播放器认识的 [MusicInfo]。
///
/// 音质按源文件后缀推断 —— 网关不转码，文件是什么就是什么。
///
/// 放在 core 而不是 NAS 页面里：首页「新入库」、搜索命中本地库都需要
/// 这一步转换，不能为了一个 20 行的纯函数反向依赖某个 feature 页面。
MusicInfo nasTrackToMusicInfo(NasTrack track) {
  final quality = switch (track.ext?.toLowerCase()) {
    'flac' => Quality.flac,
    'ape' => Quality.ape,
    'wav' => Quality.wav,
    _ => Quality.k320,
  };
  return MusicInfo(
    id: track.id,
    name: track.title,
    singer: track.artist,
    source: MusicSource.nas,
    interval: track.intervalLabel,
    meta: MusicMeta(
      songId: track.id,
      albumName: track.album,
      qualitys: [QualityOption(type: quality)],
      raw: <String, dynamic>{
        if (track.filename != null) 'filename': track.filename,
        if (track.ext != null) 'ext': track.ext,
      },
    ),
    raw: <String, dynamic>{
      'album': track.album,
      'filename': track.filename,
      // 播放页/锁屏需要无头封面地址：播放器拿得到网关令牌，会在播放时
      // 用这个路径现签一个，列表页不需要额外传参。
      if (track.coverPath != null && track.coverPath!.isNotEmpty)
        'coverPath': track.coverPath,
    },
  );
}

/// 网关搜索结果 / 榜单曲目 → 播放器认识的 [MusicInfo]。
///
/// 平台不在已知五个之内时返回 null，由界面提示「暂不支持」——
/// 宁可少播一首，也不要把酷狗的歌当成网易云去请求播放地址。
///
/// [artworkUrl] 是已经签好名的封面地址（见 `core/gateway/gateway_cover.dart`）。
/// 播放页和系统锁屏卡片带不了请求头，只能拿无头 URL，所以这里把签名图写进
/// `meta.picUrl`；不传时保持旧行为（封面由列表自己带请求头显示）。
///
/// 原始封面路径也会放进 `raw['coverPath']`：播放器知道网关令牌，可以在真正
/// 播放时再签名，这样列表页不需要为了封面专门传一次参数。
MusicInfo? gatewayTrackToMusicInfo(GatewayTrack track, {String? artworkUrl}) {
  final source = musicSourceFromGateway(track.source);
  if (source == null) return null;

  final quality = qualityFromGatewayBitrate(track.bitrate);
  return MusicInfo(
    id: track.id,
    name: track.title,
    singer: track.artist,
    source: source,
    interval: track.intervalLabel,
    meta: MusicMeta(
      songId: track.id,
      albumName: track.album,
      picUrl: artworkUrl,
      qualitys: [QualityOption(type: quality)],
      raw: <String, dynamic>{
        if (track.bitrate != null) 'bitrate': track.bitrate,
      },
    ),
    // 播放地址由网关签发时要用到 extra（部分平台的播放必须带它）。
    raw: <String, dynamic>{
      'extra': track.extra,
      'album': track.album,
      if (track.coverPath != null && track.coverPath!.isNotEmpty)
        'coverPath': track.coverPath,
    },
  );
}

/// [MusicInfo] → 网关曲目，用于把播放中的歌「存到 NAS」。
///
/// 与 [gatewayTrackToMusicInfo] 严格互逆：extra 和封面代理路径都从
/// `raw` 里取回来，否则入队后上游会因为缺 extra 找不到这首歌。
///
/// 本地文件（以及拿不到平台 id 的曲目）返回 null —— 它们不在任何平台库里，
/// 提交给上游只会得到一首失败任务。
GatewayTrack? musicInfoToGatewayTrack(MusicInfo music) {
  if (!music.source.isPlatform) return null;
  final id = music.id.trim();
  if (id.isEmpty) return null;

  final rawExtra = music.raw['extra'];
  final extra = switch (rawExtra) {
    final Map<String, dynamic> value => value,
    final Map value => Map<String, dynamic>.from(value),
    _ => const <String, dynamic>{},
  };
  final rawCover = music.raw['coverPath'];

  return GatewayTrack(
    id: id,
    source: gatewaySourceCode(music.source),
    title: music.name,
    artist: music.singer,
    album: music.albumName,
    duration: gatewayDurationSeconds(music.interval),
    coverPath: rawCover is String && rawCover.trim().isNotEmpty
        ? rawCover.trim()
        : null,
    extra: extra,
  );
}

/// "m:ss" → 秒。上游用它算码率，缺了也不影响入队。
int gatewayDurationSeconds(String? interval) {
  final value = interval?.trim();
  if (value == null || value.isEmpty) return 0;
  final parts = value.split(':');
  if (parts.length != 2) return 0;
  final minutes = int.tryParse(parts[0]);
  final seconds = int.tryParse(parts[1]);
  if (minutes == null || seconds == null) return 0;
  return minutes * 60 + seconds;
}
