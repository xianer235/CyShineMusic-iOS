import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../../core/gateway/gateway_client.dart';
import '../../core/gateway/gateway_models.dart';
import '../../core/services/app_logger.dart';
import '../../core/services/network_kind.dart';
import '../../core/storage/settings_store.dart';
import 'offline_models.dart';
import 'offline_store.dart';

/// 正在下载的条目及其进度（0–1）。key 与索引一致：`nas:<trackId>`。
final offlineProgressProvider = ChangeNotifierProvider<OfflineProgress>(
  (ref) => OfflineProgress(),
);

final offlineDownloaderProvider = Provider<OfflineDownloader>(
  OfflineDownloader.new,
);

/// 待下载队列与失败记录。
///
/// 为什么要串行：1 核 NAS 上并发抓取会把网关（以及上游）一起拖慢，用户看到的是
/// 「每首都很慢」；串行至少能把一首完整下完。失败项单独留着，供用户重试——
/// 半成品 `.partial` 还在，重试时走 Range 续传，不用从头来。
final offlineQueueProvider = ChangeNotifierProvider<OfflineQueue>(
  (ref) => OfflineQueue(ref),
);

class OfflineQueue extends ChangeNotifier {
  OfflineQueue(this._ref);

  final Ref _ref;

  final List<NasTrack> _pending = <NasTrack>[];
  final Map<String, NasTrack> _failed = <String, NasTrack>{};
  final Map<String, String> _failReasons = <String, String>{};
  String? _activeKey;
  String? _activeTitle;
  bool _paused = false;

  /// 切到后台时置位：iOS 会挂起网络，继续跑只会把剩下的任务排成失败。
  bool get paused => _paused;

  List<NasTrack> get pending => List.unmodifiable(_pending);
  Map<String, NasTrack> get failed => Map.unmodifiable(_failed);
  int get pendingCount => _pending.length;
  int get failedCount => _failed.length;
  String? get activeKey => _activeKey;
  String? get activeTitle => _activeTitle;

  bool isQueued(String key) =>
      _activeKey == key || _pending.any((t) => offlineKey('nas', t.id) == key);

  bool hasFailed(String key) => _failed.containsKey(key);

  /// 失败原因（网关报错、中断、校验不过）。给用户看的，不做翻译。
  String? reasonOf(String key) => _failReasons[key];

  List<({String key, NasTrack track, String reason})> get failures => [
    for (final entry in _failed.entries)
      (
        key: entry.key,
        track: entry.value,
        reason: _failReasons[entry.key] ?? '未知原因',
      ),
  ];

  void enqueue(Iterable<NasTrack> tracks) {
    final store = _ref.read(offlineStoreProvider);
    var changed = false;
    for (final track in tracks) {
      final key = offlineKey('nas', track.id);
      if (store.any((e) => e.key == key)) continue;
      if (isQueued(key)) continue;
      _failed.remove(key);
      _failReasons.remove(key);
      _pending.add(track);
      changed = true;
    }
    if (changed) notifyListeners();
  }

  NasTrack? takeNext() {
    if (_pending.isEmpty) return null;
    return _pending.removeAt(0);
  }

  void markActive(NasTrack track) {
    _activeKey = offlineKey('nas', track.id);
    _activeTitle = track.title;
    notifyListeners();
  }

  void pause() {
    if (_paused) return;
    _paused = true;
    notifyListeners();
  }

  void resumeState() {
    if (!_paused) return;
    _paused = false;
    notifyListeners();
  }

  /// 被暂停打断的当前曲目放回队首，恢复后接着下（.partial 续传）。
  void requeueFront(NasTrack track) {
    _pending.insert(0, track);
    notifyListeners();
  }

  void markIdle() {
    _activeKey = null;
    _activeTitle = null;
    notifyListeners();
  }

  void markDone(String key) {
    _failed.remove(key);
    _failReasons.remove(key);
    notifyListeners();
  }

  void markFailed(NasTrack track, String reason) {
    final key = offlineKey('nas', track.id);
    _failed[key] = track;
    _failReasons[key] = reason;
    AppLogger.write('offline', 'queued fail ${track.title}: $reason');
    notifyListeners();
  }

  void removePending(String key) {
    final before = _pending.length;
    _pending.removeWhere((t) => offlineKey('nas', t.id) == key);
    if (_pending.length != before) notifyListeners();
  }

  void clearFailed() {
    if (_failed.isEmpty) return;
    _failed.clear();
    _failReasons.clear();
    notifyListeners();
  }

  /// 忽略单条失败（不再提示，也不算重试）。
  void dismissFailure(String key) {
    _failed.remove(key);
    _failReasons.remove(key);
    notifyListeners();
  }
}

class OfflineProgress extends ChangeNotifier {
  final Map<String, double> _values = <String, double>{};

  double? valueFor(String key) => _values[key];

  bool isBusy(String key) => _values.containsKey(key);

  void set(String key, double value) {
    _values[key] = value.clamp(0.0, 1.0);
    notifyListeners();
  }

  void clear(String key) {
    if (_values.remove(key) != null) notifyListeners();
  }
}

/// 把 NAS 库里的曲目下载到手机。
///
/// 走网关签发的 `/api/stream/{token}`（10 分钟有效）：已下载的字节写进
/// `.partial`，重试/重签后用 `Range` 续传，**不从头再来**。
/// 只有 `.partial` 改名成功、大小校验通过，才写入离线索引。
class OfflineDownloader {
  OfflineDownloader(this._ref);

  final Ref _ref;

  /// 同一时刻只跑一条队列。用户连点「整组下载」不会叠出两条流水线。
  bool _pumping = false;

  /// 当前正在传输的请求。切后台时取消它，让出网络。
  CancelToken? _activeToken;

  /// 切到后台：停掉队列与当前请求。半成品保留，回前台续传。
  void pause() {
    final queue = _ref.read(offlineQueueProvider);
    if (queue.paused) return;
    queue.pause();
    _activeToken?.cancel('paused');
  }

  /// 回到前台：接着下。
  Future<void> resume() async {
    final queue = _ref.read(offlineQueueProvider);
    if (!queue.paused) return;
    queue.resumeState();
    await _pump();
  }

  final Dio _dio = Dio(
    BaseOptions(
      connectTimeout: const Duration(seconds: 15),
      receiveTimeout: const Duration(minutes: 10),
      // 自己判状态码：200 与 206 的处理方式不同。
      validateStatus: (_) => true,
    ),
  );

  /// 把一批曲目排进队列，串行下载。已经在手机上或有排队的会被跳过。
  ///
  /// 返回 false 表示被「仅 Wi-Fi 下载」拦下了——调用方要把这个原因告诉用户，
  /// 否则点了下载什么都没发生，看起来像坏了。
  Future<bool> enqueue(Iterable<NasTrack> tracks) async {
    final settings = _ref.read(settingsProvider);
    if (settings.offlineWifiOnly && await isOnCellularOnly()) {
      AppLogger.write('offline', 'blocked: cellular with wifi-only on');
      return false;
    }
    _ref.read(offlineQueueProvider).enqueue(tracks);
    await _pump();
    return true;
  }

  /// 重试全部失败项（`.partial` 还在，走 Range 续传）。
  /// 同样受「仅 Wi-Fi 下载」限制，返回 false 表示被拦下。
  Future<bool> retryFailed() async {
    final settings = _ref.read(settingsProvider);
    if (settings.offlineWifiOnly && await isOnCellularOnly()) return false;
    final queue = _ref.read(offlineQueueProvider);
    final tracks = queue.failed.values.toList();
    if (tracks.isEmpty) return true;
    queue.enqueue(tracks);
    await _pump();
    return true;
  }

  Future<void> _pump() async {
    if (_pumping) return;
    _pumping = true;
    final queue = _ref.read(offlineQueueProvider);
    try {
      while (true) {
        if (queue.paused) break;
        final track = queue.takeNext();
        if (track == null) break;
        final key = offlineKey('nas', track.id);
        final token = CancelToken();
        _activeToken = token;
        queue.markActive(track);
        try {
          await download(track, cancelToken: token);
          queue.markDone(key);
        } catch (error) {
          if (token.isCancelled) {
            // 主动暂停不算失败：放回队首，回前台继续。
            queue.requeueFront(track);
            break;
          }
          // 单首失败不该中断整条队列：记下来，让用户稍后一键重试。
          queue.markFailed(track, '$error');
        } finally {
          if (identical(_activeToken, token)) _activeToken = null;
        }
      }
    } finally {
      queue.markIdle();
      _pumping = false;
    }
  }

  Future<OfflineEntry> download(
    NasTrack track, {
    CancelToken? cancelToken,
  }) async {
    final client = _ref.read(gatewayClientProvider);
    if (client == null) {
      throw StateError('还没配置音乐库网关，无法下载');
    }
    final store = _ref.read(offlineStoreProvider.notifier);
    final progress = _ref.read(offlineProgressProvider);
    final key = offlineKey('nas', track.id);
    progress.set(key, 0);

    try {
      final info = await client.playUrl(track.id);
      final url = client.streamUri(info);
      if (url.isEmpty) throw StateError('网关没有返回可下载地址');

      final ext = _extensionOf(track);
      final docs = await getApplicationDocumentsDirectory();
      final dir = Directory(p.join(docs.path, 'Offline', 'nas'));
      await dir.create(recursive: true);
      final target = File(p.join(dir.path, '${_safeName(track.id)}.$ext'));
      final partial = File('${target.path}.partial');

      final offset = await partial.exists() ? await partial.length() : 0;
      final received = await _transfer(
        url: url,
        partial: partial,
        offset: offset,
        onProgress: (value) => progress.set(key, value),
        cancelToken: cancelToken,
      );

      if (await target.exists()) await target.delete();
      final file = await partial.rename(target.path);
      final length = await file.length();
      if (length <= 0) throw StateError('下载结果为空文件');
      if (received > 0 && length != received) {
        // 续传拼接过但长度对不上：宁可判失败，也不要留一个能播一半的文件。
        throw StateError('文件长度校验失败（$length / $received）');
      }

      final entry = OfflineEntry(
        source: 'nas',
        trackId: track.id,
        title: track.title,
        artist: track.displayArtist,
        album: track.album,
        ext: ext,
        relativePath: p.relative(file.path, from: docs.path),
        bytes: length,
        durationSec: track.duration,
        coverPath: track.coverPath,
        updatedAt: DateTime.now().millisecondsSinceEpoch,
      );
      await store.upsert(entry);
      await AppLogger.write('offline', 'done ${track.title} bytes=$length');
      return entry;
    } catch (error) {
      if (cancelToken?.isCancelled != true) {
        // 半成品故意保留：下一次点重试可以接着下。
        await AppLogger.write('offline', 'fail ${track.title}: $error');
      }
      rethrow;
    } finally {
      progress.clear(key);
    }
  }

  /// 返回本次写入的总字节数（含续传前已有的部分）。
  Future<int> _transfer({
    required String url,
    required File partial,
    required int offset,
    required ValueChanged<double> onProgress,
    CancelToken? cancelToken,
  }) async {
    final response = await _dio.get<ResponseBody>(
      url,
      options: Options(
        responseType: ResponseType.stream,
        followRedirects: true,
        headers: {if (offset > 0) 'Range': 'bytes=$offset-'},
      ),
      cancelToken: cancelToken,
    );

    final status = response.statusCode ?? 0;
    final body = response.data;
    if (body == null) throw StateError('空响应（HTTP $status）');
    if (status >= 400) throw StateError('下载失败（HTTP $status）');

    // 206 = 服务端接受了 Range；200 = 没接受，必须从头写，否则文件会拼接错位。
    final append = status == 206 && offset > 0;
    if (status == 200 && offset > 0 && await partial.exists()) {
      await partial.delete();
    }

    final contentLength =
        int.tryParse(response.headers.value(Headers.contentLengthHeader) ?? '') ??
        0;
    final expected = contentLength > 0
        ? contentLength + (append ? offset : 0)
        : 0;
    var received = append ? offset : 0;

    final sink = partial.openWrite(
      mode: append ? FileMode.append : FileMode.write,
    );
    try {
      await for (final chunk in body.stream) {
        sink.add(chunk);
        received += chunk.length;
        if (expected > 0) onProgress(received / expected);
      }
    } finally {
      await sink.flush();
      await sink.close();
    }

    if (expected > 0 && received < expected) {
      throw StateError('下载中断（$received / $expected）');
    }
    onProgress(1);
    return received;
  }

  /// 删除某条离线文件的磁盘内容（索引由 store 负责）。
  Future<void> deleteFiles(OfflineEntry entry) async {
    final file = await entry.resolveFile();
    if (await file.exists()) await file.delete();
    final partial = File('${file.path}.partial');
    if (await partial.exists()) await partial.delete();
  }

  String _extensionOf(NasTrack track) {
    String normalize(String? value) {
      final trimmed = (value ?? '').trim().toLowerCase();
      if (trimmed.isEmpty) return '';
      return trimmed.startsWith('.') ? trimmed.substring(1) : trimmed;
    }

    final fromField = normalize(track.ext);
    if (fromField.isNotEmpty) return fromField;
    final fromName = normalize(p.extension(track.filename ?? ''));
    return fromName.isEmpty ? 'mp3' : fromName;
  }

  /// 网关的 id 通常已经是 slug；这里只是防止出现路径分隔符。
  String _safeName(String value) => value.replaceAll(RegExp(r'[\\/]'), '_');
}
