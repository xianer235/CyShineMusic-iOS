/// 网关（musicdl-gateway）返回的数据模型。
///
/// 字段命名以网关的对外契约为准（`02-网关功能清单.md`），不跟随上游
/// music-dl 的原始字段名 —— 上游改名时只需要改网关，App 不受影响。
library;

class NasTrack {
  const NasTrack({
    required this.id,
    required this.title,
    required this.artist,
    required this.album,
    required this.duration,
    this.coverPath,
    this.filename,
    this.ext,
    this.size,
    this.extra = const <String, dynamic>{},
  });

  final String id;
  final String title;
  final String artist;
  final String album;

  /// 秒。上游缺元信息时为 0，表示"未知时长"。
  final int duration;

  /// 网关封面路径（`/api/cover?url=...`），需要带令牌请求。
  /// 上游没有封面时为 null，界面用占位图。
  final String? coverPath;

  final String? filename;
  final String? ext;
  final int? size;
  final Map<String, dynamic> extra;

  /// 播放页展示用的时长文本，格式与各平台一致的 `m:ss`。
  /// 未知时长返回 null，让界面自行决定是否占位。
  String? get intervalLabel {
    if (duration <= 0) return null;
    final minutes = duration ~/ 60;
    final seconds = duration % 60;
    return '$minutes:${seconds.toString().padLeft(2, '0')}';
  }

  String get displayArtist => artist.trim().isEmpty ? '未知歌手' : artist.trim();

  factory NasTrack.fromJson(Map<String, dynamic> json) {
    final cover = (json['cover'] as String?)?.trim();
    final sizeRaw = json['size'];
    return NasTrack(
      id: (json['id'] as String?) ?? '',
      title: ((json['title'] as String?) ?? '').trim(),
      artist: ((json['artist'] as String?) ?? '').trim(),
      album: ((json['album'] as String?) ?? '').trim(),
      duration: switch (json['duration']) {
        final int value => value,
        final num value => value.toInt(),
        final String value => int.tryParse(value) ?? 0,
        _ => 0,
      },
      coverPath: (cover == null || cover.isEmpty) ? null : cover,
      filename: json['filename'] as String?,
      ext: json['ext'] as String?,
      size: switch (sizeRaw) {
        final int value => value,
        final num value => value.toInt(),
        _ => null,
      },
      extra: switch (json['extra']) {
        final Map<String, dynamic> value => value,
        final Map value => Map<String, dynamic>.from(value),
        _ => const <String, dynamic>{},
      },
    );
  }
}

class NasTrackPage {
  const NasTrackPage({
    required this.tracks,
    required this.total,
    required this.offset,
    required this.limit,
    required this.hasMore,
  });

  final List<NasTrack> tracks;
  final int total;
  final int offset;
  final int limit;
  final bool hasMore;

  factory NasTrackPage.fromJson(Map<String, dynamic> json) {
    final rawTracks = json['tracks'];
    final tracks = <NasTrack>[];
    if (rawTracks is List) {
      for (final item in rawTracks) {
        if (item is Map<String, dynamic>) {
          tracks.add(NasTrack.fromJson(item));
        } else if (item is Map) {
          tracks.add(NasTrack.fromJson(Map<String, dynamic>.from(item)));
        }
      }
    }
    return NasTrackPage(
      tracks: tracks,
      total: (json['total'] as num?)?.toInt() ?? tracks.length,
      offset: (json['offset'] as num?)?.toInt() ?? 0,
      limit: (json['limit'] as num?)?.toInt() ?? tracks.length,
      hasMore: json['hasMore'] == true,
    );
  }
}

/// `/api/play/local/{id}` 的返回。
///
/// `url` 是绝对地址，`path` 是相对路径；反代协议判断出错时（例如显示成
/// `http://` 而 iOS 要求 https），用 `path` 拼上自己配置的地址更可靠。
class NasPlayInfo {
  const NasPlayInfo({
    required this.path,
    required this.url,
    required this.expiresAt,
    required this.duration,
  });

  final String path;
  final String url;
  final DateTime? expiresAt;
  final int duration;

  factory NasPlayInfo.fromJson(Map<String, dynamic> json) {
    return NasPlayInfo(
      path: (json['path'] as String?) ?? '',
      url: (json['url'] as String?) ?? '',
      expiresAt: DateTime.tryParse((json['expiresAt'] as String?) ?? ''),
      duration: (json['duration'] as num?)?.toInt() ?? 0,
    );
  }
}

/// `/healthz` 的返回，用于设置页的"测试连接"。
class GatewayHealth {
  const GatewayHealth({
    required this.status,
    required this.version,
    required this.upstreamReachable,
    required this.upstreamStatusCode,
    required this.latencyMs,
    required this.authValid,
    required this.authLastError,
    required this.upstreamReason,
  });

  final String status;
  final String version;
  final bool upstreamReachable;
  final int? upstreamStatusCode;
  final int? latencyMs;

  /// music-dl 的登录态。false 表示网关活着但没登上上游，
  /// 此时列表和播放都会失败，需要在 NAS 上检查账号密码。
  final bool authValid;
  final String? authLastError;
  final String? upstreamReason;

  bool get isHealthy => status == 'ok' && upstreamReachable && authValid;

  factory GatewayHealth.fromJson(Map<String, dynamic> json) {
    final upstream = switch (json['upstream']) {
      final Map<String, dynamic> value => value,
      final Map value => Map<String, dynamic>.from(value),
      _ => const <String, dynamic>{},
    };
    final auth = switch (upstream['auth']) {
      final Map<String, dynamic> value => value,
      final Map value => Map<String, dynamic>.from(value),
      _ => const <String, dynamic>{},
    };
    return GatewayHealth(
      status: (json['status'] as String?) ?? 'unknown',
      version: (json['version'] as String?) ?? '',
      upstreamReachable: upstream['reachable'] == true,
      upstreamStatusCode: (upstream['statusCode'] as num?)?.toInt(),
      latencyMs: (upstream['latencyMs'] as num?)?.toInt(),
      authValid: auth['valid'] == true,
      authLastError: (auth['lastError'] as String?)?.trim(),
      upstreamReason: (upstream['reason'] as String?)?.trim(),
    );
  }
}

/// 网关 A 节统一歌曲对象（搜索/榜单/歌单共用）。
class GatewayTrack {
  const GatewayTrack({
    required this.id,
    required this.source,
    required this.title,
    required this.artist,
    required this.album,
    required this.duration,
    this.coverPath,
    this.extra = const <String, dynamic>{},
    this.bitrate,
    this.previewOnly = false,
    this.url,
  });

  final String id;
  final String source;
  final String title;
  final String artist;
  final String album;
  final int duration;
  final String? coverPath;
  final Map<String, dynamic> extra;
  final String? bitrate;
  final bool previewOnly;
  final String? url;

  String get displayArtist => artist.trim().isEmpty ? '未知歌手' : artist.trim();
  String? get intervalLabel {
    if (duration <= 0) return null;
    return '${duration ~/ 60}:${(duration % 60).toString().padLeft(2, '0')}';
  }

  factory GatewayTrack.fromJson(Map<String, dynamic> json) {
    final cover = (json['cover'] as String?)?.trim();
    return GatewayTrack(
      id: (json['id'] as String?) ?? '',
      source: (json['source'] as String?) ?? '',
      title: ((json['title'] as String?) ?? '').trim(),
      artist: ((json['artist'] as String?) ?? '').trim(),
      album: ((json['album'] as String?) ?? '').trim(),
      duration: (json['duration'] as num?)?.toInt() ?? 0,
      coverPath: (cover == null || cover.isEmpty) ? null : cover,
      extra: switch (json['extra']) {
        final Map<String, dynamic> value => value,
        final Map value => Map<String, dynamic>.from(value),
        _ => const <String, dynamic>{},
      },
      bitrate: (json['bitrate'] as String?)?.trim(),
      previewOnly: json['previewOnly'] == true,
      url: (json['url'] as String?)?.trim(),
    );
  }
}

/// 网关歌单卡片。
class GatewayCollection {
  const GatewayCollection({
    required this.id,
    required this.source,
    required this.name,
    required this.coverPath,
    required this.creator,
    required this.trackCount,
    this.kind,
  });

  final String id;
  final String source;
  final String name;
  final String? coverPath;
  final String creator;
  final int trackCount;
  final String? kind;

  factory GatewayCollection.fromJson(Map<String, dynamic> json) {
    final cover = (json['cover'] as String?)?.trim();
    return GatewayCollection(
      id: (json['id'] as String?) ?? '',
      source: (json['source'] as String?) ?? '',
      name: ((json['name'] as String?) ?? '').trim(),
      coverPath: (cover == null || cover.isEmpty) ? null : cover,
      creator: ((json['creator'] as String?) ?? '').trim(),
      trackCount: (json['trackCount'] as num?)?.toInt() ?? 0,
      kind: (json['kind'] as String?)?.trim(),
    );
  }
}

/// 网关榜单分组。
class GatewayToplistGroup {
  const GatewayToplistGroup({
    required this.source,
    required this.name,
    required this.items,
  });

  final String source;
  final String name;
  final List<GatewayToplistItem> items;

  factory GatewayToplistGroup.fromJson(Map<String, dynamic> json) {
    final raw = json['items'];
    final items = <GatewayToplistItem>[];
    if (raw is List) {
      for (final item in raw) {
        if (item is Map<String, dynamic>) {
          items.add(GatewayToplistItem.fromJson(item));
        } else if (item is Map) {
          items.add(GatewayToplistItem.fromJson(Map<String, dynamic>.from(item)));
        }
      }
    }
    return GatewayToplistGroup(
      source: (json['source'] as String?) ?? '',
      name: (json['name'] as String?) ?? '',
      items: items,
    );
  }
}

class GatewayToplistItem {
  const GatewayToplistItem({
    required this.id,
    required this.source,
    required this.name,
    this.coverPath,
    this.updateFrequency,
  });

  final String id;
  final String source;
  final String name;
  final String? coverPath;
  final String? updateFrequency;

  factory GatewayToplistItem.fromJson(Map<String, dynamic> json) {
    final cover = (json['cover'] as String?)?.trim();
    return GatewayToplistItem(
      id: (json['id'] as String?) ?? '',
      source: (json['source'] as String?) ?? '',
      name: ((json['name'] as String?) ?? '').trim(),
      coverPath: (cover == null || cover.isEmpty) ? null : cover,
      updateFrequency: (json['updateFrequency'] as String?)?.trim(),
    );
  }
}

/// `/api/play/{source}/{id}` 的返回（所有平台通用，不只本地库）。
class GatewayPlayInfo {
  const GatewayPlayInfo({
    required this.path,
    required this.url,
    required this.bitrate,
    required this.previewOnly,
    required this.switchedFrom,
    this.song,
  });

  final String path;
  final String url;
  final String bitrate;
  final bool previewOnly;
  final String switchedFrom;
  final GatewayTrack? song;

  factory GatewayPlayInfo.fromJson(Map<String, dynamic> json) {
    final rawSong = json['song'];
    return GatewayPlayInfo(
      path: (json['path'] as String?) ?? '',
      url: (json['url'] as String?) ?? '',
      bitrate: (json['bitrate'] as String?) ?? '',
      previewOnly: json['previewOnly'] == true,
      switchedFrom: (json['switchedFrom'] as String?) ?? '',
      song: rawSong is Map<String, dynamic>
          ? GatewayTrack.fromJson(rawSong)
          : null,
    );
  }
}

/// `/api/downloads` 的返回。
class GatewayDownloadResult {
  const GatewayDownloadResult({required this.accepted, required this.skipped});
  final int accepted;
  final int skipped;

  factory GatewayDownloadResult.fromJson(Map<String, dynamic> json) {
    return GatewayDownloadResult(
      accepted: (json['accepted'] as num?)?.toInt() ?? 0,
      skipped: (json['skipped'] as num?)?.toInt() ?? 0,
    );
  }
}

/// `/api/downloads` 队列查询的归一化结果。
class GatewayDownloadQueue {
  const GatewayDownloadQueue({
    required this.tasks,
    required this.counts,
    required this.total,
    required this.hasMore,
    required this.progressMode,
  });

  final List<GatewayDownloadTask> tasks;
  final Map<String, int> counts;
  final int total;
  final bool hasMore;
  final String progressMode;

  factory GatewayDownloadQueue.fromJson(Map<String, dynamic> json) {
    final rawTasks = json['tasks'];
    final tasks = <GatewayDownloadTask>[];
    if (rawTasks is List) {
      for (final item in rawTasks) {
        if (item is Map<String, dynamic>) {
          tasks.add(GatewayDownloadTask.fromJson(item));
        } else if (item is Map) {
          tasks.add(GatewayDownloadTask.fromJson(Map<String, dynamic>.from(item)));
        }
      }
    }
    final rawCounts = json['counts'];
    return GatewayDownloadQueue(
      tasks: tasks,
      counts: switch (rawCounts) {
        final Map<String, int> value => value,
        final Map value => value.map((k, v) => MapEntry('$k', (v as num).toInt())),
        _ => const <String, int>{},
      },
      total: (json['total'] as num?)?.toInt() ?? 0,
      hasMore: json['hasMore'] == true,
      progressMode: (json['progressMode'] as String?) ?? 'status',
    );
  }
}

class GatewayDownloadTask {
  const GatewayDownloadTask({
    required this.id,
    required this.title,
    required this.artist,
    required this.status,
    this.error,
  });

  final String id;
  final String title;
  final String artist;
  final String status;
  final String? error;

  factory GatewayDownloadTask.fromJson(Map<String, dynamic> json) {
    return GatewayDownloadTask(
      id: (json['id'] as String?) ?? '',
      title: (json['title'] as String?) ?? '',
      artist: (json['artist'] as String?) ?? '',
      status: (json['status'] as String?) ?? '',
      error: (json['error'] as String?)?.trim(),
    );
  }
}
