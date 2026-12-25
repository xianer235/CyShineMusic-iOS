import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../gateway/gateway_client.dart';
import '../gateway/gateway_identity.dart';
import '../gateway/gateway_models.dart';
import '../models/enums.dart';
import '../models/music_info.dart';
import '../models/music_url.dart';
import '../services/app_logger.dart';
import '../storage/settings_store.dart';
import 'music_source_controller.dart';
import 'music_source_models.dart';
import 'music_source_runtime.dart';
import 'music_source_store.dart';

typedef MusicSourceUrlConsumer<T> =
    Future<T> Function(MusicSourceRecord source, MusicUrl url);

/// 内置 NAS 音源的记录 id。用户导入的脚本 id 由脚本自己声明，
/// 用这个固定值避免撞车。
const String kNasSourceRecordId = 'nas-gateway';

/// 网关播放在线曲目时用的记录 id，与 NAS 那条区分开。
const String kGatewaySourceRecordId = 'musicdl-gateway';

/// 播放器把 NAS 库当作一个"内置音源"来看待。
///
/// 它不是用户导入的 JS 脚本，但播放链路（`_playRemoteMusic`）要求有个
/// 来源记录来回答"支持哪些音质"，所以这里造一条常驻记录。这样换源、
/// 来源徽标、音质选择等既有能力都不需要为 NAS 写特例。
final MusicSourceRecord _nasSourceRecord = MusicSourceRecord(
  id: kNasSourceRecordId,
  name: '服务器库',
  description: '经网关直连 music-dl 的本地文件',
  author: 'musicdl-gateway',
  homepage: '',
  version: '',
  origin: 'builtin',
  importedAt: DateTime.fromMillisecondsSinceEpoch(0),
  updatedAt: DateTime.fromMillisecondsSinceEpoch(0),
  capabilities: const {
    MusicSource.nas: [Quality.flac, Quality.k320, Quality.k128],
  },
);

/// 配了网关之后，五个在线平台也走网关取播放地址（网关负责预检与换源）。
///
/// 单独起一条记录是为了让失败提示说人话：在线曲目失败了不该显示
/// "服务器库"，那会让人以为播的是本地文件。
final MusicSourceRecord _gatewaySourceRecord = MusicSourceRecord(
  id: kGatewaySourceRecordId,
  name: 'music-dl 网关',
  description: '经网关预检并换源后播放',
  author: 'musicdl-gateway',
  homepage: '',
  version: '',
  origin: 'builtin',
  importedAt: DateTime.fromMillisecondsSinceEpoch(0),
  updatedAt: DateTime.fromMillisecondsSinceEpoch(0),
  capabilities: const {
    MusicSource.wy: [Quality.flac, Quality.k320, Quality.k128],
    MusicSource.tx: [Quality.flac, Quality.k320, Quality.k128],
    MusicSource.kg: [Quality.flac, Quality.k320, Quality.k128],
    MusicSource.kw: [Quality.flac, Quality.k320, Quality.k128],
    MusicSource.mg: [Quality.flac, Quality.k320, Quality.k128],
    MusicSource.nas: [Quality.flac, Quality.k320, Quality.k128],
  },
);

abstract interface class MusicUrlResolver {
  Future<MusicUrl> resolve({
    required MusicInfo music,
    required Quality quality,
  });

  Future<Quality> highestQualityFor(MusicInfo music);

  Future<MusicSourceFallbackResult<T>> useFirstAvailable<T>({
    required MusicInfo music,
    required Quality quality,
    required MusicSourceUrlConsumer<T> use,
    Set<String> excludedSourceIds = const <String>{},
    bool Function()? isCancelled,
    bool Function(Object error)? shouldFallbackOnConsumerError,
  });
}

class LocalMusicUrlResolver implements MusicUrlResolver {
  const LocalMusicUrlResolver(this._ref);

  final Ref _ref;

  @override
  Future<MusicUrl> resolve({
    required MusicInfo music,
    required Quality quality,
  }) async {
    final result = await useFirstAvailable<MusicUrl>(
      music: music,
      quality: quality,
      use: (_, url) async => url,
    );
    return result.value;
  }

  @override
  Future<Quality> highestQualityFor(MusicInfo music) async {
    // NAS 曲目的音质由源文件本身决定（网关不转码），直接取元信息里的。
    if (music.source == MusicSource.nas) return music.bestQuality;

    // 配了网关时音质由上游决定，网关不转码；直接取搜索结果里的音质，
    // 不再依赖 JS 音源脚本声明的能力（那正是"没配置音源"提示的来源）。
    if (_ref.read(gatewayClientProvider) != null) return music.bestQuality;

    final sourceState = await _ref.read(musicSourceControllerProvider.future);
    final enabled = sourceState.enabledRecords;
    if (enabled.isEmpty) {
      throw const MusicSourceRuntimeException('请先在设置中导入并启用音源');
    }
    final candidates = sourceState.enabledFor(music.source);
    if (candidates.isEmpty) {
      throw MusicSourceRuntimeException('已启用的音源均不支持${music.source.label}');
    }
    return highestMusicSourceQuality(
      sourceQualities: candidates.expand(
        (source) => source.qualitiesFor(music.source),
      ),
      trackQualities: music.sortedQualities.map((item) => item.type),
    );
  }

  @override
  Future<MusicSourceFallbackResult<T>> useFirstAvailable<T>({
    required MusicInfo music,
    required Quality quality,
    required MusicSourceUrlConsumer<T> use,
    Set<String> excludedSourceIds = const <String>{},
    bool Function()? isCancelled,
    bool Function(Object error)? shouldFallbackOnConsumerError,
  }) async {
    // 配了网关时，所有平台的播放地址都由网关签发（B1 含预检与换源），
    // 不再走 JS 音源脚本 —— 这是"没配置音源"提示的根治点。
    // 没配网关时保留底座原有的 JS 音源链路，不影响通用播放器能力。
    final client = _ref.read(gatewayClientProvider);
    if (client != null) {
      return _useGateway(
        client: client,
        music: music,
        quality: quality,
        use: use,
        isCancelled: isCancelled,
      );
    }

    final sourceState = await _ref.read(musicSourceControllerProvider.future);
    if (sourceState.enabledRecords.isEmpty) {
      throw const MusicSourceRuntimeException('请先在设置中导入并启用音源');
    }
    final supported = sourceState.enabledFor(music.source);
    if (supported.isEmpty) {
      throw MusicSourceRuntimeException('已启用的音源均不支持${music.source.label}');
    }
    final sources = supported;

    final failures = <MusicSourceAttemptFailure>[];
    final qualityCandidates = musicSourceQualityFallbacks(
      requested: quality,
      sourceQualities: sources.expand(
        (source) => source.qualitiesFor(music.source),
      ),
    );
    final scripts = <String, String>{};
    for (final resolvedQuality in qualityCandidates) {
      final attemptedSourceIds = <String>[];
      for (final source in sources) {
        // A late playback failure excludes this source only at the quality
        // that just failed. The same source must remain eligible after the
        // resolver downgrades to the next quality.
        if (resolvedQuality == quality &&
            excludedSourceIds.contains(source.id)) {
          continue;
        }
        final sourceQualities = source.qualitiesFor(music.source);
        final supportsQuality = sourceQualities.isEmpty
            ? resolvedQuality == quality
            : sourceQualities.contains(resolvedQuality);
        if (!supportsQuality) continue;
        if (isCancelled?.call() ?? false) {
          throw const MusicSourceFallbackCancelledException();
        }
        attemptedSourceIds.add(source.id);
        var consumerStarted = false;
        try {
          var script = scripts[source.id];
          if (script == null) {
            script = await _ref
                .read(musicSourceStoreProvider)
                .readScript(source.id);
            scripts[source.id] = script;
          }
          final url = await _ref
              .read(musicSourceRuntimeProvider)
              .resolveWithSource(
                record: source,
                script: script,
                music: music,
                quality: resolvedQuality,
              );
          if (isCancelled?.call() ?? false) {
            throw const MusicSourceFallbackCancelledException();
          }
          consumerStarted = true;
          final value = await use(source, url);
          if (isCancelled?.call() ?? false) {
            throw const MusicSourceFallbackCancelledException();
          }
          return MusicSourceFallbackResult(
            source: source,
            value: value,
            attemptedSourceIds: List.unmodifiable(attemptedSourceIds),
          );
        } on MusicSourceFallbackCancelledException {
          rethrow;
        } catch (error, stackTrace) {
          if (consumerStarted &&
              shouldFallbackOnConsumerError != null &&
              !shouldFallbackOnConsumerError(error)) {
            rethrow;
          }
          failures.add(
            MusicSourceAttemptFailure(
              source: source,
              quality: resolvedQuality,
              error: error,
            ),
          );
          await AppLogger.write(
            'music-source',
            'fallback failed source=${source.name} '
                'quality=${resolvedQuality.code} song=${music.name}: $error\n'
                '$stackTrace',
          );
          if (isCancelled?.call() ?? false) {
            throw const MusicSourceFallbackCancelledException();
          }
        }
      }
    }
    throw MusicSourceFallbackException(failures);
  }

  /// 向网关换一个带签名、10 分钟有效的播放地址。
  ///
  /// NAS 曲目走本地特化接口（跳过预检，秒开）；在线平台曲目走 B1
  /// （网关做 inspect 预检与 score≥0.75 的换源）。两者返回的流地址
  /// 形状一致，播放器不区分。
  Future<MusicSourceFallbackResult<T>> _useGateway<T>({
    required GatewayClient client,
    required MusicInfo music,
    required Quality quality,
    required MusicSourceUrlConsumer<T> use,
    bool Function()? isCancelled,
  }) async {
    late final String uri;
    try {
      if (music.source == MusicSource.nas) {
        final info = await client.playUrl(music.id);
        uri = client.streamUri(info);
      } else {
        final info = await client.playAny(
          source: _gatewaySourceCode(music.source),
          id: music.id,
          name: music.name,
          artist: music.singer,
          album: music.meta.albumName,
          duration: _durationSeconds(music.interval),
          extra: _playExtra(music),
          // 「边听边存」的开关在 App 设置里，跟着这次点播一起告诉网关；
          // 网关不再有全局强制入库的环境变量。当前身份没有「写服务器库」
          // 能力时（游客 / 全站只读）直接不传，网关即使收到也会忽略。
          autoSave:
              _ref.read(settingsProvider).autoSaveOnPlay &&
              _ref.gatewayCan(GatewayCapability.libraryWrite),
        );
        // 用自己配置的地址 + 相对路径，绕开反代 X-Forwarded-Proto 漏配。
        uri = info.path.isNotEmpty ? '${client.baseUrl}${info.path}' : info.url;
      }
    } on GatewayException catch (error) {
      await AppLogger.write(
        'music-source',
        'gateway resolve failed kind=${error.kind.name} '
            'source=${music.source.code} song=${music.name}: ${error.message}',
      );
      throw MusicSourceRuntimeException(error.displayMessage);
    }

    if (isCancelled?.call() ?? false) {
      throw const MusicSourceFallbackCancelledException();
    }
    if (uri.trim().isEmpty) {
      throw const MusicSourceRuntimeException('网关没有返回播放地址');
    }

    // NAS 曲目用 NAS 那条记录，在线曲目用网关那条，失败提示才不会串味。
    final record = music.source == MusicSource.nas
        ? _nasSourceRecord
        : _gatewaySourceRecord;
    final value = await use(record, MusicUrl(url: uri, type: quality));
    return MusicSourceFallbackResult(
      source: record,
      value: value,
      attemptedSourceIds: [record.id],
    );
  }
}

/// App 平台代码 → music-dl 平台代码。
/// 五个内置平台的 code 与 music-dl 的 source 不同名，这里做映射。
String _gatewaySourceCode(MusicSource source) => switch (source) {
  MusicSource.wy => 'netease',
  MusicSource.tx => 'qq',
  MusicSource.kg => 'kugou',
  MusicSource.kw => 'kuwo',
  MusicSource.mg => 'migu',
  MusicSource.nas => 'local',
  _ => source.code,
};

/// 播放要用的 extra 放在 MusicInfo.raw 里（由网关搜索结果转换时写入）。
Map<String, dynamic>? _playExtra(MusicInfo music) {
  final raw = music.raw['extra'];
  if (raw is Map<String, dynamic> && raw.isNotEmpty) return raw;
  if (raw is Map && raw.isNotEmpty) return Map<String, dynamic>.from(raw);
  return null;
}

/// "m:ss" → 秒。网关预检用它算码率，缺了不影响播放。
int? _durationSeconds(String? interval) {
  if (interval == null || interval.isEmpty) return null;
  final parts = interval.split(':');
  if (parts.length != 2) return null;
  final m = int.tryParse(parts[0]);
  final s = int.tryParse(parts[1]);
  if (m == null || s == null) return null;
  return m * 60 + s;
}

class MusicSourceFallbackResult<T> {
  const MusicSourceFallbackResult({
    required this.source,
    required this.value,
    this.attemptedSourceIds = const [],
  });

  final MusicSourceRecord source;
  final T value;
  final List<String> attemptedSourceIds;
}

class MusicSourceAttemptFailure {
  const MusicSourceAttemptFailure({
    required this.source,
    required this.error,
    this.quality,
  });

  final MusicSourceRecord source;
  final Object error;
  final Quality? quality;
}

class MusicSourceFallbackException implements Exception {
  const MusicSourceFallbackException(this.failures);

  final List<MusicSourceAttemptFailure> failures;

  @override
  String toString() {
    if (failures.isEmpty) return '所有已启用音源均无法播放这首歌';
    final last = failures.last;
    final quality = last.quality;
    final suffix = quality == null ? '' : ' ${quality.code}';
    return '所有已启用音源均无法播放这首歌（已尝试 ${failures.length} 次）：'
        '${last.source.name}$suffix：${last.error}';
  }
}

class MusicSourceFallbackCancelledException implements Exception {
  const MusicSourceFallbackCancelledException();
}

Quality chooseMusicSourceQuality({
  required Quality requested,
  required Iterable<Quality> sourceQualities,
  required Iterable<Quality> trackQualities,
}) {
  final rankedSupported = rankMusicSourceQualities(sourceQualities);
  if (rankedSupported.isEmpty) return requested;
  final supported = rankedSupported.toSet();

  // The active source is the authority for requests it explicitly supports.
  // Search metadata is often incomplete and must not silently downgrade one.
  if (supported.contains(requested)) return requested;

  final available = trackQualities.toSet();
  final candidates = [
    for (final quality in rankedSupported)
      if (available.isEmpty || available.contains(quality)) quality,
  ];
  if (candidates.isEmpty) {
    throw const MusicSourceRuntimeException('歌曲与音源没有可用的共同音质');
  }
  final requestedRank = kQualityRank.indexOf(requested);
  for (final quality in candidates) {
    if (kQualityRank.indexOf(quality) >= requestedRank) return quality;
  }
  return candidates.first;
}

List<Quality> musicSourceQualityFallbacks({
  required Quality requested,
  required Iterable<Quality> sourceQualities,
}) {
  final supported = sourceQualities.toSet();
  final requestedRank = kQualityRank.indexOf(requested);
  return List<Quality>.unmodifiable([
    requested,
    for (var index = requestedRank + 1; index < kQualityRank.length; index++)
      if (supported.contains(kQualityRank[index])) kQualityRank[index],
  ]);
}

Quality highestMusicSourceQuality({
  required Iterable<Quality> sourceQualities,
  required Iterable<Quality> trackQualities,
}) {
  final rankedSource = rankMusicSourceQualities(sourceQualities);
  if (rankedSource.isNotEmpty) return rankedSource.first;

  final rankedTrack = rankMusicSourceQualities(trackQualities);
  return rankedTrack.isEmpty ? Quality.k128 : rankedTrack.first;
}

List<Quality> rankMusicSourceQualities(Iterable<Quality> qualities) {
  final values = qualities.toSet();
  return [
    for (final quality in kQualityRank)
      if (values.contains(quality)) quality,
  ];
}

final musicUrlResolverProvider = Provider<MusicUrlResolver>(
  LocalMusicUrlResolver.new,
);
