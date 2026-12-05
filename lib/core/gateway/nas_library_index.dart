import '../models/music_info.dart';
import 'gateway_models.dart';

/// NAS 音乐库的「这首歌已经有了」索引。
///
/// 网关只给一份库列表（`/api/library/tracks`），本地曲目的 id 是 music-dl
/// 扫盘时生成的，和在线平台的 `来源:id` 对不上 —— 唯一能对上的是
/// 歌名 + 歌手（+ 时长）。所以这里按「归一化歌名」建表，再用歌手与
/// 时长做一次交叉校验，避免把同名翻唱误判成已存在。
///
/// 判定偏保守：宁可多问一次网关（上游对重复入队本来就会跳过），
/// 也不要在列表里给一首其实没下的歌打上「已在 NAS」。
class NasLibraryIndex {
  NasLibraryIndex._(List<_NasEntry> entries)
    : _entries = entries,
      _byTitle = _groupByTitle(entries);

  /// 库里曲目数。只为诊断与测试暴露，不参与匹配。
  int get trackCount => _entries.length;

  final List<_NasEntry> _entries;

  /// 歌名 → 候选（同名不同歌手/版本会有多条）。
  final Map<String, List<_NasEntry>> _byTitle;

  factory NasLibraryIndex.fromTracks(Iterable<NasTrack> tracks) {
    return NasLibraryIndex._([
      for (final track in tracks) _NasEntry.of(track),
    ]);
  }

  /// 库里是否已有这首歌。
  ///
  /// 先按歌名找候选，再要求歌手有关联（一方包含另一方、或任一方未知歌手）
  /// 且时长相差不超过 [nasDurationToleranceSeconds] 秒。
  ///
  /// 时长校验不能省：同一首歌的现场版、加长版和录音室版歌名歌手完全一样，
  /// 只靠名字会把「其实没下过的现场版」误标成已存在。
  bool containsMusic(MusicInfo music) => contains(
    title: music.name,
    artist: music.singer,
    durationSeconds: _durationOf(music),
  );

  bool contains({
    required String title,
    required String artist,
    int durationSeconds = 0,
  }) {
    final titleKey = normalizeNasMatchText(title);
    if (titleKey.isEmpty) return false;
    final artistKey = normalizeNasMatchText(artist);

    final candidates = _byTitle[titleKey];
    if (candidates == null) return false;
    for (final candidate in candidates) {
      if (!_durationCompatible(durationSeconds, candidate.duration)) continue;
      if (_artistsCompatible(artistKey, candidate.artistKey)) return true;
    }
    return false;
  }

  /// 提交入队成功后，把这几首直接算作「已在库」。
  ///
  /// 不重新拉一次整库：网关要 2~3 个请求才能拉完，而用户刚点完下载
  /// 就要看到标记变化。乐观标记的代价只是「入队失败时显示早了一点」，
  /// 下次进页面重新拉库会自行纠正。
  NasLibraryIndex withMusics(Iterable<MusicInfo> musics) {
    final extra = [
      for (final music in musics)
        _NasEntry(
          titleKey: normalizeNasMatchText(music.name),
          artistKey: normalizeNasMatchText(music.singer),
          duration: _durationOf(music),
        ),
    ].where((entry) => entry.titleKey.isNotEmpty).toList();
    if (extra.isEmpty) return this;
    return NasLibraryIndex._([..._entries, ...extra]);
  }

  static Map<String, List<_NasEntry>> _groupByTitle(List<_NasEntry> entries) {
    final out = <String, List<_NasEntry>>{};
    for (final entry in entries) {
      if (entry.titleKey.isEmpty) continue;
      out.putIfAbsent(entry.titleKey, () => <_NasEntry>[]).add(entry);
    }
    return out;
  }
}

class _NasEntry {
  const _NasEntry({
    required this.titleKey,
    required this.artistKey,
    required this.duration,
  });

  factory _NasEntry.of(NasTrack track) => _NasEntry(
    titleKey: normalizeNasMatchText(track.title),
    artistKey: normalizeNasMatchText(track.artist),
    duration: track.duration,
  );

  final String titleKey;
  final String artistKey;

  /// 秒。上游缺元信息时为 0，表示「未知时长」，不参与时长校验。
  final int duration;
}

/// 时长允许的误差。文件内嵌的时长和平台曲目时长都可能有 1~3 秒出入
/// （片头静音、抓取口径不同），5 秒足够宽也足够区分同名的另一个版本。
const int nasDurationToleranceSeconds = 5;

bool _durationCompatible(int wanted, int candidate) {
  if (wanted <= 0 || candidate <= 0) return true;
  return (wanted - candidate).abs() <= nasDurationToleranceSeconds;
}

bool _artistsCompatible(String left, String right) {
  final a = _withoutUnknownArtist(left);
  final b = _withoutUnknownArtist(right);
  if (a.isEmpty || b.isEmpty) return true;
  if (a == b) return true;
  // 「周杰伦/费玉清」与「周杰伦」这类合作曲：归一化去掉分隔符后是前缀/包含关系。
  if (a.length >= 2 && b.contains(a)) return true;
  if (b.length >= 2 && a.contains(b)) return true;
  return false;
}

String _withoutUnknownArtist(String normalized) {
  return switch (normalized) {
    'unknown' || '未知' || '未知歌手' || '未知艺术家' || '群星' => '',
    _ => normalized,
  };
}

int _durationOf(MusicInfo music) {
  final interval = music.interval?.trim();
  if (interval == null || interval.isEmpty) return 0;
  final parts = interval.split(':');
  if (parts.length != 2) return 0;
  final minutes = int.tryParse(parts[0]);
  final seconds = int.tryParse(parts[1]);
  if (minutes == null || seconds == null) return 0;
  return minutes * 60 + seconds;
}

/// 匹配用的归一化：全角转半角、丢掉括号里的版本说明、只保留
/// 文字与数字。
///
/// 「七里香 (Live)」与「七里香」算同一首，但「七里香（伴奏）」也会被
/// 当成同一首 —— 这一点是有意的：伴奏版本同样不该重复下载，而且在线
/// 平台上「同名 + 同时长」的伴奏极少见。
String normalizeNasMatchText(String input) {
  if (input.isEmpty) return '';
  var text = input.toLowerCase();

  // 全角 ASCII（含全角括号、全角空格）→ 半角。
  text = text.replaceAllMapped(
    RegExp(r'[\uFF01-\uFF5E]'),
    (match) => String.fromCharCode(match.group(0)!.codeUnitAt(0) - 0xFEE0),
  );

  // 括号里的版本/出处说明（(Live)、[Remix]、【电视剧片尾曲】）不参与比较。
  text = text.replaceAll(RegExp(r'\([^)]*\)|\[[^\]]*\]'), '');
  text = text.replaceAll(RegExp(r'【[^】]*】'), '');

  final buffer = StringBuffer();
  for (final rune in text.runes) {
    if (_isMeaningfulRune(rune)) buffer.writeCharCode(rune);
  }
  return buffer.toString();
}

bool _isMeaningfulRune(int rune) {
  if (rune >= 0x30 && rune <= 0x39) return true; // 0-9
  if (rune >= 0x61 && rune <= 0x7A) return true; // a-z
  if (rune >= 0x4E00 && rune <= 0x9FFF) return true; // 汉字
  if (rune >= 0x3040 && rune <= 0x30FF) return true; // 日文假名
  if (rune >= 0xAC00 && rune <= 0xD7AF) return true; // 韩文
  return false;
}
