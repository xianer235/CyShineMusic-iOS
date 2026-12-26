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
    this.modifiedAt,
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

  /// 网关返回的 `modified_at`：上游文件的修改 / 入库时间（字符串原样，格式由上游决定）。
  /// 旧网关（< v0.6.5）不返回这个字段，此时为 null，界面上排到最后。
  final String? modifiedAt;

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
    final modifiedRaw = (json['modified_at'] as String?)?.trim();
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
      modifiedAt: (modifiedRaw == null || modifiedRaw.isEmpty)
          ? null
          : modifiedRaw,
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
/// 网关的备份存储状态（`/healthz` 的 `storage` 段）。
///
/// 备份失败时用户第一反应是去 NAS 上翻目录，却分不清「没配环境变量」和
/// 「卷挂了但写不进」。网关把两种情况分开报，这里原样带出来给界面显示。
class GatewayStorage {
  const GatewayStorage({
    required this.configured,
    required this.writable,
    required this.path,
    required this.problem,
  });

  /// 设了 `GATEWAY_DATA_DIR`。
  final bool configured;

  /// 真的能建目录、能写文件（网关写过探针并删掉了）。
  final bool writable;

  /// 备份文件所在目录，例如 `/data/app-state`。
  final String path;

  /// 不可用时的原因（人话），可用时为空。
  final String problem;

  bool get ready => configured && writable;

  /// 界面上的一行字。能写时带路径，用户想自己去看文件也知道去哪。
  String get summary {
    if (ready) return path.isEmpty ? '可用' : '可用 · $path';
    if (!configured) return '没开启';
    return problem.isEmpty ? '写不进去' : problem;
  }

  factory GatewayStorage.fromJson(Map<String, dynamic> json) {
    return GatewayStorage(
      configured: json['configured'] == true,
      writable: json['writable'] == true,
      path: (json['path'] as String?)?.trim() ?? '',
      problem: (json['problem'] as String?)?.trim() ?? '',
    );
  }
}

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
    this.storage,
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

  /// 歌单备份能不能存。网关 < v0.6.4 没有这一段，此时为 null（未知）。
  final GatewayStorage? storage;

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
      storage: switch (json['storage']) {
        final Map<String, dynamic> value => GatewayStorage.fromJson(value),
        final Map value => GatewayStorage.fromJson(
          Map<String, dynamic>.from(value),
        ),
        _ => null,
      },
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

/// `/api/search`、歌单/榜单/专辑详情共用的曲目分页。
///
/// `name` / `cover` / `creator` 是详情页的头部信息：老版本网关不返回，
/// 解析成空值，界面用已有摘要或 id 兜底；网关后续补上后 App 无需再改。
class GatewayTrackPage {
  const GatewayTrackPage({
    required this.songs,
    required this.total,
    required this.page,
    required this.pageSize,
    required this.totalPages,
    this.name = '',
    this.coverPath,
    this.creator = '',
  });

  final List<GatewayTrack> songs;
  final int total;
  final int page;
  final int pageSize;
  final int totalPages;
  final String name;
  final String? coverPath;
  final String creator;

  bool get hasMore => totalPages > page;

  factory GatewayTrackPage.fromJson(Map<String, dynamic> json) {
    final raw = json['songs'];
    final songs = <GatewayTrack>[];
    if (raw is List) {
      for (final item in raw) {
        if (item is Map<String, dynamic>) {
          songs.add(GatewayTrack.fromJson(item));
        } else if (item is Map) {
          songs.add(GatewayTrack.fromJson(Map<String, dynamic>.from(item)));
        }
      }
    }
    final cover = (json['cover'] as String?)?.trim();
    final total = (json['total'] as num?)?.toInt() ?? songs.length;
    final pageSize = (json['pageSize'] as num?)?.toInt() ?? songs.length;
    final totalPages =
        (json['totalPages'] as num?)?.toInt() ??
        (pageSize > 0 ? (total + pageSize - 1) ~/ pageSize : 1);
    return GatewayTrackPage(
      songs: songs,
      total: total,
      page: (json['page'] as num?)?.toInt() ?? 1,
      pageSize: pageSize <= 0 ? songs.length : pageSize,
      totalPages: totalPages <= 0 ? 1 : totalPages,
      name: ((json['name'] as String?) ?? '').trim(),
      coverPath: (cover == null || cover.isEmpty) ? null : cover,
      creator: ((json['creator'] as String?) ?? '').trim(),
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
          items.add(
            GatewayToplistItem.fromJson(Map<String, dynamic>.from(item)),
          );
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
          tasks.add(
            GatewayDownloadTask.fromJson(Map<String, dynamic>.from(item)),
          );
        }
      }
    }
    final rawCounts = json['counts'];
    return GatewayDownloadQueue(
      tasks: tasks,
      counts: switch (rawCounts) {
        final Map<String, int> value => value,
        final Map value => value.map(
          (k, v) => MapEntry('$k', (v as num).toInt()),
        ),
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

/// `/api/downloads/history` 里的一条服务器下载记录。
///
/// 与队列任务不同，记录不带错误信息，也没有可操作的队列状态机；
/// 只用于回看「哪些歌已经存到服务器过」。
class GatewayDownloadHistoryTask {
  const GatewayDownloadHistoryTask({
    required this.id,
    required this.title,
    required this.artist,
    required this.status,
    required this.finishedAt,
  });

  final String id;
  final String title;
  final String artist;
  final String status;

  /// 上游归一成的秒级 RFC3339（或空串）。
  final String finishedAt;

  factory GatewayDownloadHistoryTask.fromJson(Map<String, dynamic> json) {
    return GatewayDownloadHistoryTask(
      id: (json['id'] as String?) ?? '',
      title: ((json['title'] as String?) ?? '').trim(),
      artist: ((json['artist'] as String?) ?? '').trim(),
      status: ((json['status'] as String?) ?? '').trim(),
      finishedAt: ((json['finishedAt'] as String?) ?? '').trim(),
    );
  }
}

/// `/api/downloads/history` 的分页结果。
class GatewayDownloadHistoryPage {
  const GatewayDownloadHistoryPage({
    required this.tasks,
    required this.total,
    required this.page,
  });

  final List<GatewayDownloadHistoryTask> tasks;
  final int total;
  final int page;

  factory GatewayDownloadHistoryPage.fromJson(Map<String, dynamic> json) {
    final rawTasks = json['tasks'];
    final tasks = <GatewayDownloadHistoryTask>[];
    if (rawTasks is List) {
      for (final item in rawTasks) {
        if (item is Map<String, dynamic>) {
          tasks.add(GatewayDownloadHistoryTask.fromJson(item));
        } else if (item is Map) {
          tasks.add(
            GatewayDownloadHistoryTask.fromJson(
              Map<String, dynamic>.from(item),
            ),
          );
        }
      }
    }
    final rawTotal = (json['total'] as num?)?.toInt() ?? 0;
    return GatewayDownloadHistoryPage(
      tasks: tasks,
      total: rawTotal < tasks.length ? tasks.length : rawTotal,
      page: (json['page'] as num?)?.toInt() ?? 1,
    );
  }
}

/// `/api/downloads/container` 的返回（整单入队）。
///
/// `total` 是上游认下的整单曲目数，比 `accepted + skipped` 更能说明
/// "整单有没有被完整收下"；缺省时按两者之和兜底。
class GatewayContainerResult {
  const GatewayContainerResult({
    required this.accepted,
    required this.skipped,
    required this.total,
  });

  final int accepted;
  final int skipped;
  final int total;

  factory GatewayContainerResult.fromJson(Map<String, dynamic> json) {
    final accepted = (json['accepted'] as num?)?.toInt() ?? 0;
    final skipped = (json['skipped'] as num?)?.toInt() ?? 0;
    return GatewayContainerResult(
      accepted: accepted,
      skipped: skipped,
      total: (json['total'] as num?)?.toInt() ?? accepted + skipped,
    );
  }
}

/// `/api/selfcheck` 里的单项结果。
///
/// `failure` 只有两种取值：`request`（请求就没成功）和 `structure`
/// （请求成功但页面里解析不出东西）。分开是因为下一步完全不同：
/// 前者查网络/登录，后者只能更新网关镜像。
class GatewaySelfCheckItem {
  const GatewaySelfCheckItem({
    required this.name,
    required this.pass,
    required this.detail,
    required this.failure,
  });

  final String name;
  final bool pass;
  final String detail;
  final String failure;

  /// 上游页面结构变了，解析规则要跟着改。
  bool get isStructureFailure => !pass && failure == 'structure';

  /// 请求层失败，通常是上游没起来或登录态失效。
  bool get isRequestFailure => !pass && failure == 'request';

  factory GatewaySelfCheckItem.fromJson(Map<String, dynamic> json) {
    return GatewaySelfCheckItem(
      name: ((json['name'] as String?) ?? '').trim(),
      pass: json['pass'] == true,
      detail: ((json['detail'] as String?) ?? '').trim(),
      failure: ((json['failure'] as String?) ?? '').trim(),
    );
  }
}

/// `/api/selfcheck` 的返回。
class GatewaySelfCheck {
  const GatewaySelfCheck({
    required this.status,
    required this.passed,
    required this.total,
    required this.results,
  });

  final String status;
  final int passed;
  final int total;
  final List<GatewaySelfCheckItem> results;

  bool get allPassed => total > 0 && passed >= total;
  bool get hasStructureFailure =>
      results.any((item) => item.isStructureFailure);

  factory GatewaySelfCheck.fromJson(Map<String, dynamic> json) {
    final raw = json['results'];
    final results = <GatewaySelfCheckItem>[];
    if (raw is List) {
      for (final item in raw) {
        if (item is Map<String, dynamic>) {
          results.add(GatewaySelfCheckItem.fromJson(item));
        } else if (item is Map) {
          results.add(
            GatewaySelfCheckItem.fromJson(Map<String, dynamic>.from(item)),
          );
        }
      }
    }
    return GatewaySelfCheck(
      status: (json['status'] as String?) ?? 'unknown',
      passed: (json['passed'] as num?)?.toInt() ?? 0,
      total: (json['total'] as num?)?.toInt() ?? results.length,
      results: results,
    );
  }
}

/// music-dl 里的"集合"（`/api/library/collections`）。
///
/// 与网关 A 节的 [GatewayCollection] 不是一回事：那边是上游平台上的
/// 歌单/榜单卡片，这边是 music-dl 自己库里的集合（导入过的整单）。
class NasCollection {
  const NasCollection({
    required this.id,
    required this.name,
    required this.description,
    required this.coverPath,
    required this.kind,
    required this.source,
    required this.trackCount,
    required this.createdAt,
  });

  final String id;
  final String name;
  final String description;
  final String? coverPath;
  final String kind;
  final String source;
  final int trackCount;
  final String createdAt;

  factory NasCollection.fromJson(Map<String, dynamic> json) {
    final cover = (json['cover'] as String?)?.trim();
    return NasCollection(
      id: (json['id'] as String?) ?? '',
      name: ((json['name'] as String?) ?? '').trim(),
      description: ((json['description'] as String?) ?? '').trim(),
      coverPath: (cover == null || cover.isEmpty) ? null : cover,
      kind: ((json['kind'] as String?) ?? '').trim(),
      source: ((json['source'] as String?) ?? '').trim(),
      trackCount: (json['trackCount'] as num?)?.toInt() ?? 0,
      createdAt: ((json['createdAt'] as String?) ?? '').trim(),
    );
  }
}

/// App 自己在服务器上的那份备份（`/api/app-state/{name}`）。
///
/// `rev` 是服务器侧版本号：写的时候要把读到的 rev 带上，服务器发现对不上
/// 会拒绝（另一台设备先写过），客户端合并后再写，避免互相覆盖。
class AppStateRecord {
  const AppStateRecord({required this.rev, this.updatedAt, this.data});

  final int rev;
  final DateTime? updatedAt;

  /// 原样保存的业务数据（歌单备份是 `{schemaVersion, playlists, deleted}`）。
  final Object? data;

  bool get hasData => data != null;

  static const AppStateRecord empty = AppStateRecord(rev: 0);

  factory AppStateRecord.fromJson(Map<String, dynamic> json) {
    final rawRev = json['rev'];
    return AppStateRecord(
      rev: rawRev is int ? rawRev : int.tryParse('$rawRev') ?? 0,
      updatedAt: DateTime.tryParse(
        json['updatedAt']?.toString() ?? '',
      )?.toLocal(),
      data: json['data'],
    );
  }
}

/// 写入时 rev 对不上：`current` 是服务器上现在那份，合并后带新 rev 重写。
class AppStateConflict implements Exception {
  const AppStateConflict(this.current);

  final AppStateRecord current;

  @override
  String toString() => 'AppStateConflict(rev: ${current.rev})';
}

/// `/api/search?type=album|playlist` 的卡片分页。
///
/// 与 [GatewayTrackPage] 的区别只在于列表元素是歌单/专辑卡片；
/// 分页字段同名，界面可以共用一套翻页逻辑。
class GatewayCollectionPage {
  const GatewayCollectionPage({
    required this.items,
    required this.total,
    required this.page,
    required this.pageSize,
    required this.totalPages,
  });

  final List<GatewayCollection> items;
  final int total;
  final int page;
  final int pageSize;
  final int totalPages;

  bool get hasMore => totalPages > page;

  static const GatewayCollectionPage empty = GatewayCollectionPage(
    items: <GatewayCollection>[],
    total: 0,
    page: 1,
    pageSize: 0,
    totalPages: 1,
  );

  factory GatewayCollectionPage.fromJson(Map<String, dynamic> json) {
    final items = <GatewayCollection>[];
    final raw = json['collections'];
    if (raw is List) {
      for (final item in raw) {
        if (item is Map<String, dynamic>) {
          items.add(GatewayCollection.fromJson(item));
        } else if (item is Map) {
          items.add(
            GatewayCollection.fromJson(Map<String, dynamic>.from(item)),
          );
        }
      }
    }
    final total = (json['total'] as num?)?.toInt() ?? items.length;
    final pageSize = (json['pageSize'] as num?)?.toInt() ?? items.length;
    final totalPages =
        (json['totalPages'] as num?)?.toInt() ?? _ceilPages(total, pageSize);
    return GatewayCollectionPage(
      items: items,
      total: total,
      page: (json['page'] as num?)?.toInt() ?? 1,
      pageSize: pageSize <= 0 ? items.length : pageSize,
      totalPages: totalPages <= 0 ? 1 : totalPages,
    );
  }

  /// 上游未必给 totalPages，按 total/pageSize 自己算一份。
  static int _ceilPages(int total, int pageSize) {
    if (pageSize <= 0) return 1;
    return (total + pageSize - 1) ~/ pageSize;
  }
}

/// 网关能力名。必须与网关 `internal/auth/caps.go` 保持一致。
///
/// 能力比「角色」更准确：同样是游客，主人可以只给他听歌，也可以允许他
/// 往服务器库存歌。界面按能力决定入口显隐，`role` 只用来称呼身份。
abstract final class GatewayCapability {
  static const String read = 'read';
  static const String libraryRead = 'library-read';
  static const String backup = 'backup';
  static const String libraryWrite = 'library-write';
  static const String account = 'account';
  static const String ops = 'ops';

  static const List<String> all = <String>[
    read,
    libraryRead,
    backup,
    libraryWrite,
    account,
    ops,
  ];

  static String label(String capability) {
    return switch (capability) {
      read => '听歌与浏览',
      libraryRead => '看服务器库',
      backup => '个人云备份',
      libraryWrite => '写服务器库',
      account => '平台账号歌单',
      ops => '运维自检',
      _ => capability,
    };
  }
}

/// `/api/me` 返回的当前身份与可用能力。
///
/// 老网关没有这个接口：调用方按 [ownerAll] 处理，现有部署不受影响。
/// `capabilities` 是网关已经扣掉全局只读开关后的实际集合。
class GatewayIdentity {
  const GatewayIdentity({
    required this.name,
    required this.role,
    required this.capabilities,
    required this.serverReadOnly,
  });

  final String name;

  /// `owner` 或 `guest`；只用于称呼，权限判断一律看 [capabilities]。
  final String role;

  final Set<String> capabilities;

  /// 服务器开了全站只读总开关：所有人的 `library-write` 都失效，
  /// 界面用它解释为什么不能存歌。
  final bool serverReadOnly;

  bool get isOwner => role == 'owner';

  bool has(String capability) => capabilities.contains(capability);

  bool get canRead => has(GatewayCapability.read);
  bool get canLibraryRead => has(GatewayCapability.libraryRead);
  bool get canBackup => has(GatewayCapability.backup);
  bool get canLibraryWrite => has(GatewayCapability.libraryWrite);
  bool get canAccount => has(GatewayCapability.account);
  bool get canOps => has(GatewayCapability.ops);

  /// 称呼，例如「主人」「游客 xiaoming」。
  String get displayLabel => isOwner ? '主人' : '游客 $name';

  /// 身份卡副标题：按实际能力用人话列出来。
  String get summary {
    if (isOwner && GatewayCapability.all.every(has)) return '全部权限';
    final parts = <String>[
      if (canRead) '听歌、下载到手机',
      if (canLibraryRead) '看服务器库',
      if (canBackup) '云备份自己的歌单和收藏',
      if (canLibraryWrite) '把歌曲存到服务器库',
      if (canAccount) '看平台账号歌单',
      if (canOps) '运行解析自检',
    ];
    final text = parts.isEmpty ? '没有可用权限' : parts.join('；');
    if (!canLibraryWrite) return '$text；不能把歌曲存到服务器库';
    return text;
  }

  /// 老网关（没有 `/api/me`）当作主人全部能力。
  static const GatewayIdentity ownerAll = GatewayIdentity(
    name: 'owner',
    role: 'owner',
    capabilities: {
      GatewayCapability.read,
      GatewayCapability.libraryRead,
      GatewayCapability.backup,
      GatewayCapability.libraryWrite,
      GatewayCapability.account,
      GatewayCapability.ops,
    },
    serverReadOnly: false,
  );

  factory GatewayIdentity.fromJson(Map<String, dynamic> json) {
    final raw = json['capabilities'];
    final caps = <String>{};
    if (raw is List) {
      for (final item in raw) {
        if (item is String && item.trim().isNotEmpty) {
          caps.add(item.trim());
        }
      }
    }
    return GatewayIdentity(
      name: ((json['name'] as String?) ?? '').trim().isEmpty
          ? 'owner'
          : (json['name'] as String).trim(),
      role: ((json['role'] as String?) ?? 'guest').trim(),
      capabilities: Set<String>.unmodifiable(caps),
      serverReadOnly: json['serverReadOnly'] == true,
    );
  }
}
