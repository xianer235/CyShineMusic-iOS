import 'enums.dart';

class QualityOption {
  const QualityOption({
    required this.type,
    this.size,
    this.hash,
    this.mediaInfo,
  });

  final Quality type;
  final String? size;
  final String? hash;
  final String? mediaInfo;

  factory QualityOption.fromJson(Map<String, dynamic> json) => QualityOption(
    type: Quality.fromCode(json['type'] as String? ?? '128k'),
    size: json['size'] as String?,
    hash: json['hash'] as String?,
    mediaInfo: json['mediaInfo'] as String?,
  );

  Map<String, dynamic> toJson() => {
    'type': type.code,
    if (size != null) 'size': size,
    if (hash != null) 'hash': hash,
    if (mediaInfo != null) 'mediaInfo': mediaInfo,
  };
}

class MusicMeta {
  const MusicMeta({
    required this.songId,
    required this.albumName,
    this.picUrl,
    this.albumId,
    required this.qualitys,
    this.hash,
    this.strMediaMid,
    this.metaId,
    this.albumMid,
    this.copyrightId,
    this.lrcUrl,
    this.mrcUrl,
    this.trcUrl,
    required this.raw,
  });

  final Object songId;
  final String albumName;
  final String? picUrl;
  final Object? albumId;
  final List<QualityOption> qualitys;

  // Source-specific extras carried so they round-trip back to the server.
  final String? hash;
  final String? strMediaMid;
  final Object? metaId;
  final String? albumMid;
  final String? copyrightId;
  final String? lrcUrl;
  final String? mrcUrl;
  final String? trcUrl;

  // Original platform metadata preserved for the active music source script.
  final Map<String, dynamic> raw;

  factory MusicMeta.fromJson(Map<String, dynamic> json) {
    final qualitysRaw = json['qualitys'];
    final qualitys = <QualityOption>[];
    if (qualitysRaw is List) {
      for (final item in qualitysRaw) {
        if (item is Map<String, dynamic>) {
          qualitys.add(QualityOption.fromJson(item));
        } else if (item is Map) {
          qualitys.add(QualityOption.fromJson(Map<String, dynamic>.from(item)));
        }
      }
    }

    return MusicMeta(
      songId: (json['songId'] as Object?) ?? '',
      albumName: (json['albumName'] as String?) ?? '',
      picUrl: json['picUrl'] as String?,
      albumId: json['albumId'] as Object?,
      qualitys: qualitys,
      hash: json['hash'] as String?,
      strMediaMid: json['strMediaMid'] as String?,
      metaId: json['id'] as Object?,
      albumMid: json['albumMid'] as String?,
      copyrightId: json['copyrightId'] as String?,
      lrcUrl: json['lrcUrl'] as String?,
      mrcUrl: json['mrcUrl'] as String?,
      trcUrl: json['trcUrl'] as String?,
      raw: Map<String, dynamic>.from(json),
    );
  }

  /// 完整序列化：既保留平台原始字段（`_qualitys` 等脚本要读的键），
  /// 也把结构体里解析出来的字段写回去，保证 [MusicMeta.fromJson] 能还原。
  ///
  /// 只写 [raw] 是不够的：网关来的曲目只有 `{bitrate}` 一条原始片段，
  /// 反序列化后专辑、音质全部丢失。
  Map<String, dynamic> toJson() => {
    ...raw,
    'songId': songId,
    'albumName': albumName,
    if (picUrl != null && picUrl!.trim().isNotEmpty) 'picUrl': picUrl,
    if (albumId != null) 'albumId': albumId,
    'qualitys': [for (final option in qualitys) option.toJson()],
    if (hash != null) 'hash': hash,
    if (strMediaMid != null) 'strMediaMid': strMediaMid,
    if (metaId != null) 'id': metaId,
    if (albumMid != null) 'albumMid': albumMid,
    if (copyrightId != null) 'copyrightId': copyrightId,
    if (lrcUrl != null) 'lrcUrl': lrcUrl,
    if (mrcUrl != null) 'mrcUrl': mrcUrl,
    if (trcUrl != null) 'trcUrl': trcUrl,
  };
}

class MusicInfo {
  const MusicInfo({
    required this.id,
    required this.name,
    required this.singer,
    required this.source,
    required this.interval,
    required this.meta,
    required this.raw,
  });

  final String id;
  final String name;
  final String singer;
  final MusicSource source;
  final String? interval;
  final MusicMeta meta;
  final Map<String, dynamic> raw;

  factory MusicInfo.fromJson(Map<String, dynamic> json) {
    final metaRaw = json['meta'];
    final metaMap = metaRaw is Map<String, dynamic>
        ? metaRaw
        : (metaRaw is Map
              ? Map<String, dynamic>.from(metaRaw)
              : <String, dynamic>{});

    return MusicInfo(
      id: (json['id'] as String?) ?? '',
      name: (json['name'] as String?) ?? '',
      singer: (json['singer'] as String?) ?? '',
      source: MusicSource.fromCode((json['source'] as String?) ?? ''),
      interval: json['interval'] as String?,
      meta: MusicMeta.fromJson(metaMap),
      raw: Map<String, dynamic>.from(json),
    );
  }

  /// 完整序列化：先铺平台原始字段（`extra`、`coverPath` 等播放时要用），
  /// 再写回结构体字段。**不能只返回 [raw]**：网关来的曲目没有整包 JSON，
  /// 只写 raw 会把 id / 歌名 / 音源丢掉，歌单队列从此认不出这首歌。
  Map<String, dynamic> toJson() => {
    ...raw,
    'id': id,
    'name': name,
    'singer': singer,
    'source': source.code,
    'interval': interval,
    'meta': meta.toJson(),
  };

  List<QualityOption> get sortedQualities {
    final list = [...meta.qualitys];
    list.sort(
      (a, b) => kQualityRank.indexOf(a.type) - kQualityRank.indexOf(b.type),
    );
    return list;
  }

  Quality get bestQuality =>
      sortedQualities.isEmpty ? Quality.k128 : sortedQualities.first.type;

  Quality playbackQualityFor(OnlinePlaybackQuality preference) {
    final seen = <Quality>{};
    final available = <Quality>[
      for (final option in sortedQualities)
        if (seen.add(option.type)) option.type,
    ];
    if (available.isEmpty) return Quality.k128;

    final preferred = preference.preferredQuality;
    if (preferred == null) return available.first;
    if (available.contains(preferred)) return preferred;

    final preferredRank = kQualityRank.indexOf(preferred);
    if (preferredRank < 0) return available.first;

    Quality? closestLower;
    var closestLowerRank = kQualityRank.length;
    Quality? closestHigher;
    var closestHigherRank = -1;
    for (final quality in available) {
      final rank = kQualityRank.indexOf(quality);
      if (rank < 0) continue;
      if (rank > preferredRank && rank < closestLowerRank) {
        closestLower = quality;
        closestLowerRank = rank;
      } else if (rank < preferredRank && rank > closestHigherRank) {
        closestHigher = quality;
        closestHigherRank = rank;
      }
    }
    return closestLower ?? closestHigher ?? available.first;
  }

  String get albumName => meta.albumName;
}

/// 从「已经落盘的历史 JSON」恢复 [MusicInfo]。
///
/// 老版本保存歌单和下载记录时直接存 `MusicInfo.toJson()`，而那时它只返回平台
/// 原始片段：网关来的歌只剩 `{extra, album}`，没有 id、歌名、音源。这些歌再被
/// 读出来时会被当成「没有 id 的歌」，队列项一律判为不可播放。
///
/// 记录本身（歌单曲目 / 下载记录）一直存着 id、歌名、音源，用它们补齐即可，
/// 不需要用户重新收藏或重新下载。
MusicInfo? restoreStoredMusicInfo({
  required Map<String, dynamic>? json,
  required String fallbackId,
  required String fallbackName,
  required String fallbackSinger,
  required String fallbackAlbumName,
  required String fallbackSourceCode,
  String? fallbackPicUrl,
  String? fallbackQualityCode,
}) {
  MusicInfo? parsed;
  if (json != null) {
    try {
      parsed = MusicInfo.fromJson(json);
    } catch (_) {
      parsed = null;
    }
  }

  final parsedId = parsed?.id.trim() ?? '';
  final fallbackSource = MusicSource.tryFromCode(fallbackSourceCode.trim());
  final source = (parsed != null && parsed.source != MusicSource.all)
      ? parsed.source
      : fallbackSource;
  final id = parsedId.isNotEmpty ? parsedId : fallbackId.trim();
  if (id.isEmpty || source == null || source == MusicSource.all) return null;
  if (parsed != null && parsedId.isNotEmpty) return parsed;

  final base = json ?? const <String, dynamic>{};
  final metaRaw = base['meta'];
  final metaJson = metaRaw is Map
      ? Map<String, dynamic>.from(metaRaw)
      : <String, dynamic>{};
  final rawPicUrl = switch (metaJson['picUrl'] ?? base['picUrl']) {
    final String value when value.trim().isNotEmpty => value,
    _ => fallbackPicUrl?.trim().isNotEmpty == true ? fallbackPicUrl : null,
  };
  final qualitys = parsed == null || parsed.meta.qualitys.isEmpty
      ? [
          QualityOption(
            type: fallbackQualityCode == null
                ? Quality.k128
                : Quality.tryFromCode(fallbackQualityCode) ?? Quality.k128,
          ),
        ]
      : parsed.meta.qualitys;

  return MusicInfo(
    id: id,
    name: parsed?.name.trim().isNotEmpty == true ? parsed!.name : fallbackName,
    singer: parsed?.singer.trim().isNotEmpty == true
        ? parsed!.singer
        : fallbackSinger,
    source: source,
    interval: parsed?.interval,
    meta: MusicMeta(
      songId: parsed?.meta.songId ?? id,
      albumName: parsed?.meta.albumName.trim().isNotEmpty == true
          ? parsed!.meta.albumName
          : fallbackAlbumName,
      picUrl: rawPicUrl,
      albumId: parsed?.meta.albumId,
      qualitys: qualitys,
      hash: parsed?.meta.hash,
      strMediaMid: parsed?.meta.strMediaMid,
      metaId: parsed?.meta.metaId,
      albumMid: parsed?.meta.albumMid,
      copyrightId: parsed?.meta.copyrightId,
      lrcUrl: parsed?.meta.lrcUrl,
      mrcUrl: parsed?.meta.mrcUrl,
      trcUrl: parsed?.meta.trcUrl,
      // 原始片段要原样留着：网关播放地址、封面签名都从 raw 里读。
      raw: metaJson.isEmpty ? base : metaJson,
    ),
    raw: base,
  );
}
