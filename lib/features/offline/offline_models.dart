import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

/// 一首「已下到手机」的曲目记录。
///
/// 只存**相对 Documents 的路径**：iOS 每次重装、每次升级沙盒绝对路径都会变，
/// 存绝对路径的话第二天全部失效。真正落盘位置见 [absolutePath]。
class OfflineEntry {
  const OfflineEntry({
    required this.source,
    required this.trackId,
    required this.title,
    required this.artist,
    required this.album,
    required this.ext,
    required this.relativePath,
    required this.bytes,
    required this.durationSec,
    required this.updatedAt,
    this.coverPath,
  });

  final String source;
  final String trackId;
  final String title;
  final String artist;
  final String album;

  /// 不带点的后缀（flac / mp3 / m4a…），按 NAS 上的真实格式存，不做转码。
  final String ext;

  /// 例如 `Offline/nas/12345.flac`。
  final String relativePath;

  final int bytes;

  /// 秒。
  final int durationSec;

  /// 网关封面路径（`/api/cover?url=…`），可为空。
  final String? coverPath;

  final int updatedAt;

  String get key => offlineKey(source, trackId);

  String get sizeLabel {
    if (bytes <= 0) return '';
    final mb = bytes / (1024 * 1024);
    if (mb >= 1024) return '${(mb / 1024).toStringAsFixed(1)} GB';
    return '${mb.toStringAsFixed(mb >= 10 ? 0 : 1)} MB';
  }

  String get intervalLabel {
    if (durationSec <= 0) return '';
    final m = durationSec ~/ 60;
    final s = durationSec % 60;
    return '$m:${s.toString().padLeft(2, '0')}';
  }

  Future<File> resolveFile() async {
    final docs = await getApplicationDocumentsDirectory();
    return File(p.join(docs.path, relativePath));
  }

  OfflineEntry copyWith({int? bytes, int? updatedAt, String? relativePath}) {
    return OfflineEntry(
      source: source,
      trackId: trackId,
      title: title,
      artist: artist,
      album: album,
      ext: ext,
      relativePath: relativePath ?? this.relativePath,
      bytes: bytes ?? this.bytes,
      durationSec: durationSec,
      coverPath: coverPath,
      updatedAt: updatedAt ?? this.updatedAt,
    );
  }

  Map<String, dynamic> toJson() => {
    'source': source,
    'trackId': trackId,
    'title': title,
    'artist': artist,
    'album': album,
    'ext': ext,
    'relativePath': relativePath,
    'bytes': bytes,
    'durationSec': durationSec,
    'coverPath': coverPath,
    'updatedAt': updatedAt,
  };

  factory OfflineEntry.fromJson(Map<String, dynamic> json) {
    return OfflineEntry(
      source: (json['source'] as String?) ?? '',
      trackId: (json['trackId'] as String?) ?? '',
      title: (json['title'] as String?) ?? '',
      artist: (json['artist'] as String?) ?? '',
      album: (json['album'] as String?) ?? '',
      ext: (json['ext'] as String?) ?? 'mp3',
      relativePath: (json['relativePath'] as String?) ?? '',
      bytes: (json['bytes'] as num?)?.toInt() ?? 0,
      durationSec: (json['durationSec'] as num?)?.toInt() ?? 0,
      coverPath: json['coverPath'] as String?,
      updatedAt: (json['updatedAt'] as num?)?.toInt() ?? 0,
    );
  }

  static OfflineEntry? tryDecode(String raw) {
    try {
      final decoded = jsonDecode(raw);
      if (decoded is Map<String, dynamic>) return OfflineEntry.fromJson(decoded);
      if (decoded is Map) {
        return OfflineEntry.fromJson(Map<String, dynamic>.from(decoded));
      }
    } catch (_) {
      // 一条坏记录不该让整张索引读不出来。
    }
    return null;
  }
}

String offlineKey(String source, String trackId) => '$source:$trackId';
