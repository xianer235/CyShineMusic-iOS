import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../../core/gateway/gateway_client.dart';
import '../../core/gateway/gateway_models.dart';
import '../../core/services/app_logger.dart';
import 'offline_models.dart';
import 'offline_store.dart';

/// 正在下载的条目及其进度（0–1）。key 与索引一致：`nas:<trackId>`。
final offlineProgressProvider = ChangeNotifierProvider<OfflineProgress>(
  (ref) => OfflineProgress(),
);

final offlineDownloaderProvider = Provider<OfflineDownloader>(
  OfflineDownloader.new,
);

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

  final Dio _dio = Dio(
    BaseOptions(
      connectTimeout: const Duration(seconds: 15),
      receiveTimeout: const Duration(minutes: 10),
      // 自己判状态码：200 与 206 的处理方式不同。
      validateStatus: (_) => true,
    ),
  );

  Future<OfflineEntry> download(NasTrack track) async {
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
      // 半成品故意保留：下一次点重试可以接着下。
      await AppLogger.write('offline', 'fail ${track.title}: $error');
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
  }) async {
    final response = await _dio.get<ResponseBody>(
      url,
      options: Options(
        responseType: ResponseType.stream,
        followRedirects: true,
        headers: {if (offset > 0) 'Range': 'bytes=$offset-'},
      ),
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
