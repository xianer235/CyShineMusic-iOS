import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/ui/app_toast.dart';
import '../../offline/offline_page.dart' show formatBytes;
import '../player_controller.dart';
import 'player_layout.dart';
import 'player_palette.dart';

/// 播放页第三屏：这首歌是什么、文件在哪。
///
/// 专辑 → 歌词之后继续左滑到达。这一屏只读，不改动任何播放状态，
/// 所以不监听 position / playing，换句歌词也不会重建它。
class TrackInfoPage extends ConsumerStatefulWidget {
  const TrackInfoPage({super.key});

  @override
  ConsumerState<TrackInfoPage> createState() => _TrackInfoPageState();
}

class _TrackInfoPageState extends ConsumerState<TrackInfoPage> {
  String? _statPath;
  Future<FileStat?>? _statFuture;

  /// 同一个路径只 stat 一次：这个页面会被 PageView 反复构建，
  /// 每次 build 新建 Future 会让「大小」这一行闪「读取中」。
  Future<FileStat?>? _fileStat(String path) {
    if (_statPath == path) return _statFuture;
    _statPath = path;
    final file = File(path);
    _statFuture = file.existsSync()
        ? file.stat()
        : Future<FileStat?>.value(null);
    return _statFuture;
  }

  @override
  Widget build(BuildContext context) {
    final info = ref.watch(
      playerControllerProvider.select(
        (state) => (
          track: state.track,
          duration: state.duration,
          queueIndex: state.queueIndex,
          queueLength: state.queue.length,
        ),
      ),
    );
    final track = info.track;
    if (track == null) return const SizedBox.shrink();

    final ink = playerInk(context);
    final muted = playerMuted(context);
    final localPath = track.localPath?.trim() ?? '';
    final hasLocal = localPath.isNotEmpty;
    final duration = info.duration > Duration.zero
        ? info.duration
        : (track.duration ?? Duration.zero);
    final statFuture = hasLocal ? _fileStat(localPath) : null;

    return ListView(
      key: const PageStorageKey<String>('player-track-info-scroll'),
      padding: const EdgeInsets.fromLTRB(
        playerContentInset,
        6,
        playerContentInset,
        10,
      ),
      children: [
        _SectionLabel('歌曲', color: muted),
        _InfoCard(
          ink: ink,
          rows: [
            _InfoRow(label: '歌名', value: track.title, ink: ink, muted: muted),
            _InfoRow(label: '歌手', value: track.artist, ink: ink, muted: muted),
            _InfoRow(
              label: '专辑',
              value: track.album.trim().isEmpty ? '未知专辑' : track.album,
              ink: ink,
              muted: muted,
            ),
            _InfoRow(
              label: '来源',
              value: track.sourceLabel,
              ink: ink,
              muted: muted,
            ),
            if (track.qualityLabel.trim().isNotEmpty)
              _InfoRow(
                label: '音质',
                value: _qualityText(track.qualityLabel),
                ink: ink,
                muted: muted,
              ),
            if (duration > Duration.zero)
              _InfoRow(
                label: '时长',
                value: _durationText(duration),
                ink: ink,
                muted: muted,
              ),
            if (info.queueLength > 1)
              _InfoRow(
                label: '队列',
                value: '第 ${info.queueIndex + 1} / ${info.queueLength} 首',
                ink: ink,
                muted: muted,
              ),
          ],
        ),
        const SizedBox(height: 16),
        _SectionLabel('文件', color: muted),
        _InfoCard(
          ink: ink,
          rows: [
            _InfoRow(
              label: '状态',
              value: hasLocal ? '已保存到本机' : '在线播放，未保存',
              ink: ink,
              muted: muted,
            ),
            _InfoRow(
              label: '格式',
              value: _formatLabel(
                localPath: hasLocal ? localPath : null,
                quality: track.qualityLabel,
              ),
              ink: ink,
              muted: muted,
            ),
            if (hasLocal)
              FutureBuilder<FileStat?>(
                future: statFuture,
                builder: (context, snapshot) {
                  final waiting =
                      snapshot.connectionState != ConnectionState.done;
                  final stat = snapshot.data;
                  return _InfoRow(
                    label: '大小',
                    value: waiting
                        ? '读取中…'
                        : stat == null
                        ? '文件不存在'
                        : formatBytes(stat.size),
                    ink: ink,
                    muted: muted,
                  );
                },
              ),
            if (hasLocal)
              _InfoRow(
                label: '路径',
                value: localPath,
                ink: ink,
                muted: muted,
                copyable: true,
                multiline: true,
              ),
          ],
        ),
      ],
    );
  }

  /// 音质代号是接口值（`320k` / `flac24bit`），界面上得说人话。
  String _qualityText(String code) {
    switch (code) {
      case 'master':
        return '母带';
      case 'atmos_plus':
        return '杜比全景声+';
      case 'atmos':
        return '杜比全景声';
      case 'hires':
        return 'Hi-Res';
      case 'flac24bit':
        return 'FLAC 24bit';
      case 'flac':
        return 'FLAC';
      case 'wav':
        return 'WAV';
      case 'ape':
        return 'APE';
      case '320k':
        return '320 kbps';
      case '192k':
        return '192 kbps';
      case '128k':
        return '128 kbps';
      default:
        return code;
    }
  }

  /// 本地文件看扩展名（真实容器），在线流只能按音质推断。
  String _formatLabel({String? localPath, required String quality}) {
    if (localPath != null) {
      final name = localPath.split(RegExp(r'[\\/]')).last;
      final dot = name.lastIndexOf('.');
      if (dot > 0 && dot < name.length - 1) {
        return name.substring(dot + 1).toUpperCase();
      }
    }
    switch (quality) {
      case 'master':
      case 'atmos_plus':
      case 'atmos':
      case 'hires':
      case 'flac24bit':
      case 'flac':
        return 'FLAC';
      case 'wav':
        return 'WAV';
      case 'ape':
        return 'APE';
      case 'mp3':
      case '320k':
      case '192k':
      case '128k':
        return 'MP3';
      default:
        return '未知';
    }
  }

  String _durationText(Duration duration) {
    final hours = duration.inHours;
    final minutes = duration.inMinutes.remainder(60).toString().padLeft(2, '0');
    final seconds = duration.inSeconds.remainder(60).toString().padLeft(2, '0');
    return hours > 0 ? '$hours:$minutes:$seconds' : '${duration.inMinutes}:$seconds';
  }
}

class _SectionLabel extends StatelessWidget {
  const _SectionLabel(this.text, {required this.color});

  final String text;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(4, 2, 4, 8),
      child: Text(
        text,
        style: TextStyle(
          color: color.withValues(alpha: 0.8),
          fontSize: 12.5,
          fontWeight: FontWeight.w600,
          letterSpacing: 0.4,
        ),
      ),
    );
  }
}

class _InfoCard extends StatelessWidget {
  const _InfoCard({required this.rows, required this.ink});

  final List<Widget> rows;
  final Color ink;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.fromLTRB(14, 4, 8, 4),
      decoration: BoxDecoration(
        color: ink.withValues(alpha: 0.06),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: ink.withValues(alpha: 0.08)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          for (var i = 0; i < rows.length; i++) ...[
            if (i > 0) Divider(height: 1, color: ink.withValues(alpha: 0.06)),
            rows[i],
          ],
        ],
      ),
    );
  }
}

class _InfoRow extends StatelessWidget {
  const _InfoRow({
    required this.label,
    required this.value,
    required this.ink,
    required this.muted,
    this.copyable = false,
    this.multiline = false,
  });

  final String label;
  final String value;
  final Color ink;
  final Color muted;
  final bool copyable;
  final bool multiline;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: EdgeInsets.fromLTRB(0, multiline ? 9 : 7, 0, 7),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 46,
            child: Padding(
              padding: const EdgeInsets.only(top: 1),
              child: Text(
                label,
                style: TextStyle(
                  color: muted.withValues(alpha: 0.85),
                  fontSize: 12.5,
                  fontWeight: FontWeight.w500,
                  height: 1.3,
                ),
              ),
            ),
          ),
          Expanded(
            child: Text(
              value,
              maxLines: multiline ? 3 : 2,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: ink,
                fontSize: 13.5,
                fontWeight: FontWeight.w500,
                height: 1.3,
                fontFeatures: multiline
                    ? const [FontFeature.tabularFigures()]
                    : null,
              ),
            ),
          ),
          if (copyable)
            SizedBox.square(
              dimension: 30,
              child: IconButton(
                tooltip: '复制路径',
                padding: EdgeInsets.zero,
                visualDensity: VisualDensity.compact,
                iconSize: 16,
                color: muted,
                onPressed: () async {
                  await Clipboard.setData(ClipboardData(text: value));
                  if (!context.mounted) return;
                  showAppToast(context, '路径已复制', type: AppToastType.success);
                },
                icon: const Icon(Icons.copy_rounded),
              ),
            ),
        ],
      ),
    );
  }
}
