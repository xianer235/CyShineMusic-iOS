import 'dart:convert' show LineSplitter;
import 'dart:math' as math;

import '../../core/models/lyric_info.dart';

/// 某一时刻在唱哪一句，以及这一句是否已经唱完（进入尾奏/间奏）。
class KaraokeLinePosition {
  const KaraokeLinePosition({
    required this.index,
    required this.ended,
  });

  final int index;

  /// 已经过了这一句的时间范围：声音已经唱完，下一句还没开始。
  final bool ended;
}

class KaraokeLyrics {
  const KaraokeLyrics(this.lines);

  final List<KaraokeLyricLine> lines;

  bool get isEmpty => lines.isEmpty;

  /// 按时间码取「此刻该显示哪一句」。
  ///
  /// 与 [activeIndex] 的区别只在**前奏**：这里在第一个时间码之前返回 null，
  /// 因为那时候一个字都还没唱，抢先把第一句挂出来会让人觉得「歌词和歌对不上」。
  /// [activeIndex] 保持原样给播放页用——那边整块歌词是可见的，提前高亮第一行
  /// 反而有助于看清位置。
  KaraokeLinePosition? lineAt(Duration position) {
    if (lines.isEmpty) return null;
    final ms = position.inMilliseconds;
    if (ms < lines.first.startMs) return null;
    var index = -1;
    for (var i = 0; i < lines.length; i++) {
      if (ms < lines[i].startMs) break;
      index = i;
    }
    if (index < 0) return null;
    return KaraokeLinePosition(
      index: index,
      ended: ms >= lines[index].endMs,
    );
  }

  int activeIndex(Duration position) {
    if (lines.isEmpty) return -1;
    final ms = position.inMilliseconds;
    for (var i = 0; i < lines.length; i++) {
      final line = lines[i];
      if (ms >= line.startMs && ms < line.endMs) return i;
      if (ms < line.startMs) return math.max(0, i - 1);
    }
    return lines.length - 1;
  }
}

class KaraokeLyricLine {
  const KaraokeLyricLine({
    required this.startMs,
    required this.endMs,
    required this.text,
    this.translation,
    this.roman,
    this.words = const [],
  });

  final int startMs;
  final int endMs;
  final String text;
  final String? translation;
  final String? roman;
  final List<KaraokeWordTiming> words;

  bool get hasWordTiming => words.isNotEmpty;
}

class KaraokeWordTiming {
  const KaraokeWordTiming({
    required this.text,
    required this.startMs,
    required this.endMs,
  });

  final String text;
  final int startMs;
  final int endMs;

  double progressAt(int positionMs) {
    if (positionMs <= startMs) return 0;
    if (positionMs >= endMs) return 1;
    final duration = math.max(1, endMs - startMs);
    return ((positionMs - startMs) / duration).clamp(0, 1).toDouble();
  }
}

class KaraokeLyricsParser {
  const KaraokeLyricsParser._();

  static final _lineTimeExp = RegExp(
    r'\[(\d{1,3}(?::\d{1,3}){0,2}(?:\.\d{1,3})?)\]',
  );
  static final _leadingTimeFieldExp = RegExp(r'^(?:\[[\d:.]+\])+');
  static final _wordTimingExp = RegExp(r'<(\d+),(\d+)>');
  static final _absWordTagExp = RegExp(
    r'<(\d{1,3}(?::\d{1,3}){0,2}(?:\.\d{1,3})?)>',
  );

  /// Parses a single combined lyric string read back from a local file's
  /// embedded tag (written by `LyricBuilder.build`). That text may carry
  /// absolute-timestamp word tags (`<mm:ss.xxx>`, distinct
  /// from the API's `<offsetMs,durationMs>` word format) and, when
  /// translation/roman tracks were embedded too, reuses the main lyric's
  /// timestamps for those extra blocks. Lines are grouped by timestamp: the
  /// first occurrence is the main lyric (with its word tags converted into
  /// karaoke word timings), the second/third become translation/roman.
  static KaraokeLyrics parseEmbedded(String raw) {
    final bodiesByMs = <int, List<String>>{};
    for (final line in const LineSplitter().convert(raw.replaceAll('\r', ''))) {
      final trimmed = line.trim();
      if (trimmed.isEmpty) continue;
      final field = _leadingTimeFieldExp.firstMatch(trimmed);
      if (field == null) continue;
      final body = trimmed.substring(field.end);
      if (body.replaceAll(_absWordTagExp, '').trim().isEmpty) continue;
      for (final time in _lineTimeExp.allMatches(field.group(0)!)) {
        final ms = _parseTimeMs(time.group(1)!);
        if (ms == null) continue;
        bodiesByMs.putIfAbsent(ms, () => []).add(body);
      }
    }
    final lines = <KaraokeLyricLine>[];
    final sortedMs = bodiesByMs.keys.toList()..sort();
    for (final ms in sortedMs) {
      final bodies = bodiesByMs[ms]!;
      final words = _parseAbsoluteWords(bodies.first);
      final text = bodies.first.replaceAll(_absWordTagExp, '').trim();
      if (text.isEmpty) continue;
      String? extraAt(int index) {
        if (index >= bodies.length) return null;
        final value = bodies[index].replaceAll(_absWordTagExp, '').trim();
        return value.isEmpty ? null : value;
      }

      lines.add(
        KaraokeLyricLine(
          startMs: ms,
          endMs: words.isEmpty
              ? ms + 4000
              : math.max(ms + 1, words.map((w) => w.endMs).reduce(math.max)),
          text: text,
          translation: extraAt(1),
          roman: extraAt(2),
          words: words,
        ),
      );
    }
    return KaraokeLyrics(_finalizeLineEnds(lines));
  }

  /// Absolute word tags carry absolute timestamps and bracket each word:
  /// `<start>word<end><start>word<end>…`, where a shared boundary collapses
  /// the `<end><start>` pair into one tag. Every text chunk between two
  /// adjacent tags is therefore one word.
  static List<KaraokeWordTiming> _parseAbsoluteWords(String body) {
    final tags = _absWordTagExp.allMatches(body).toList(growable: false);
    if (tags.length < 2) return const [];
    final words = <KaraokeWordTiming>[];
    for (var i = 0; i + 1 < tags.length; i++) {
      final text = body.substring(tags[i].end, tags[i + 1].start);
      if (text.isEmpty) continue;
      final start = _parseTimeMs(tags[i].group(1)!);
      final end = _parseTimeMs(tags[i + 1].group(1)!);
      if (start == null || end == null || end < start) continue;
      words.add(
        KaraokeWordTiming(
          text: text,
          startMs: start,
          endMs: math.max(start + 1, end),
        ),
      );
    }
    return words;
  }

  static KaraokeLyrics parse(LyricInfo info) {
    final mainLines = _parseTextByTime(info.lyric);
    final translations = _parseTextByTime(info.tlyric);
    final romans = _parseTextByTime(info.rlyric);
    final wordLyric = info.lxlyric?.trim();
    var lines = wordLyric != null && wordLyric.isNotEmpty
        ? _parseWordLyric(wordLyric, mainLines, translations, romans)
        : const <KaraokeLyricLine>[];
    if (lines.isEmpty) {
      // lxlyric present but unparseable (or absent) — the plain lyric is
      // still worth showing per-line rather than reporting "no lyrics".
      lines = _parsePlainLyric(info.lyric, translations, romans);
    }
    return KaraokeLyrics(_finalizeLineEnds(lines));
  }

  static List<KaraokeLyricLine> _parseWordLyric(
    String lrc,
    Map<int, String> mainLines,
    Map<int, String> translations,
    Map<int, String> romans,
  ) {
    final lines = <KaraokeLyricLine>[];
    for (final raw in const LineSplitter().convert(lrc.replaceAll('\r', ''))) {
      final line = raw.trim();
      if (line.isEmpty) continue;
      final field = _leadingTimeFieldExp.firstMatch(line);
      if (field == null) continue;
      final body = line.substring(field.end).trim();
      if (body.isEmpty) continue;
      final text = _stripInlineTags(body.replaceAll(_wordTimingExp, '')).trim();
      if (text.isEmpty) continue;
      // 一行可能挂多个时间标签（副歌重复最常见：[01:07.89][02:15.02]同一句）。
      // 旧实现只取第一个，后面几次出现的歌词就整段丢了。这里逐个时间各出一行，
      // 逐字时间按相对第一个时间标签的位移平移。
      final starts = <int>[
        for (final time in _lineTimeExp.allMatches(field.group(0)!))
          if (_parseTimeMs(time.group(1)!) case final ms?) ms,
      ];
      if (starts.isEmpty) continue;
      final baseStart = starts.first;
      // 逐字有两种写法：API 的 `<相对偏移,时长>`，以及 KRC 转出来的
      // 行内绝对时间 `[mm:ss.x]字`。前者优先，后者兜底。
      final relativeWords = _parseWords(body, baseStart);
      final leadTags = _lineTimeExp.allMatches(field.group(0)!).length;
      final baseWords = relativeWords.isNotEmpty
          ? relativeWords
          : (leadTags == 1
                ? _parseInlineWords(body, lineStartMs: baseStart)
                : const <KaraokeWordTiming>[]);
      for (final startMs in starts) {
        final shift = startMs - baseStart;
        final words = shift == 0
            ? baseWords
            : [
                for (final word in baseWords)
                  KaraokeWordTiming(
                    text: word.text,
                    startMs: word.startMs + shift,
                    endMs: word.endMs + shift,
                  ),
              ];
        final extendedTrackAnchor = _matchingMainLineStart(
          mainLines,
          text,
          startMs,
        );
        final endMs = words.isEmpty
            ? startMs + 4000
            : math.max(startMs + 1, words.map((w) => w.endMs).reduce(math.max));
        lines.add(
          KaraokeLyricLine(
            startMs: startMs,
            endMs: endMs,
            text: text,
            translation: _nearestLine(translations, extendedTrackAnchor),
            roman: _nearestLine(romans, extendedTrackAnchor),
            words: words,
          ),
        );
      }
    }
    lines.sort((a, b) => a.startMs.compareTo(b.startMs));
    return lines;
  }

  static List<KaraokeWordTiming> _parseWords(String body, int lineStartMs) {
    final matches = _wordTimingExp.allMatches(body).toList(growable: false);
    if (matches.isEmpty) return const [];
    final words = <KaraokeWordTiming>[];
    for (var i = 0; i < matches.length; i++) {
      final match = matches[i];
      final relStart = int.tryParse(match.group(1)!);
      final duration = int.tryParse(match.group(2)!);
      if (relStart == null || duration == null) continue;
      final textStart = match.end;
      final textEnd = i + 1 < matches.length
          ? matches[i + 1].start
          : body.length;
      final text = body.substring(textStart, textEnd);
      if (text.isEmpty) continue;
      final startMs = lineStartMs + relStart;
      words.add(
        KaraokeWordTiming(
          text: text,
          startMs: startMs,
          endMs: math.max(startMs + 1, startMs + duration),
        ),
      );
    }
    return words;
  }

  /// 行内逐字标签：`[01:02.2]你[01:02.5]好[01:03.0]世[01:03.4]界`。
  ///
  /// 这是酷狗 KRC 转 LRC 后最常见的逐字形态：每个字（词）前面挂一个
  /// 绝对时间标签，而不是 API 那种 `<相对偏移,时长>`。以前这类行会被当成
  /// 普通歌词，标签原样显示在屏幕上（"[01:02.5]好"）。这里把它拆成
  /// 词级时间，交给既有的逐字高亮渲染。
  static List<KaraokeWordTiming> _parseInlineWords(
    String body, {
    int? lineStartMs,
  }) {
    final matches = _lineTimeExp.allMatches(body).toList(growable: false);
    if (matches.isEmpty) return const [];
    final words = <KaraokeWordTiming>[];
    // 行首标签已被剥离，所以第一个词可能挂在第一个行内标签**之前**
    // （`[00:10.0]你[00:10.5]好` → body 是 `你[00:10.5]好`）。
    final leading = body.substring(0, matches.first.start);
    final firstStart = _parseTimeMs(matches.first.group(1)!);
    if (leading.trim().isNotEmpty && lineStartMs != null) {
      words.add(
        KaraokeWordTiming(
          text: leading,
          startMs: lineStartMs,
          endMs: math.max(lineStartMs + 1, firstStart ?? lineStartMs + 400),
        ),
      );
    }
    for (var i = 0; i < matches.length; i++) {
      final startMs = _parseTimeMs(matches[i].group(1)!);
      if (startMs == null) continue;
      final textStart = matches[i].end;
      final textEnd = i + 1 < matches.length
          ? matches[i + 1].start
          : body.length;
      final text = body.substring(textStart, textEnd);
      if (text.trim().isEmpty) continue;
      final next = i + 1 < matches.length
          ? _parseTimeMs(matches[i + 1].group(1)!)
          : null;
      words.add(
        KaraokeWordTiming(
          text: text,
          startMs: startMs,
          endMs: math.max(startMs + 1, next ?? startMs + 400),
        ),
      );
    }
    return words;
  }

  static String _stripInlineTags(String body) {
    return body.replaceAll(_lineTimeExp, '');
  }

  static List<KaraokeLyricLine> _parsePlainLyric(
    String lrc,
    Map<int, String> translations,
    Map<int, String> romans,
  ) {
    final lines = <KaraokeLyricLine>[];
    for (final raw in const LineSplitter().convert(lrc.replaceAll('\r', ''))) {
      final line = raw.trim();
      if (line.isEmpty) continue;
      final field = _leadingTimeFieldExp.firstMatch(line);
      if (field == null) continue;
      final body = line.substring(field.end).trim();
      if (body.isEmpty) continue;
      final firstLeadMs = _parseTimeMs(
        _lineTimeExp.firstMatch(field.group(0)!)!.group(1)!,
      );
      final inlineWords = _parseInlineWords(body, lineStartMs: firstLeadMs);
      final text = _stripInlineTags(body).trim();
      if (text.isEmpty) continue;
      // 行内标签是绝对时间，只有行首仅一个标签时才对得上；副歌重复
      // （[01:07.89][02:15.02]同一句）各次出现的词时间不同，宁可不逐字。
      final leadTags = _lineTimeExp.allMatches(field.group(0)!).length;
      final words = leadTags == 1 ? inlineWords : const <KaraokeWordTiming>[];
      for (final match in _lineTimeExp.allMatches(field.group(0)!)) {
        final startMs = _parseTimeMs(match.group(1)!);
        if (startMs == null) continue;
        lines.add(
          KaraokeLyricLine(
            startMs: startMs,
            endMs: startMs + 4000,
            text: text,
            translation: _nearestLine(translations, startMs),
            roman: _nearestLine(romans, startMs),
            words: words,
          ),
        );
      }
    }
    lines.sort((a, b) => a.startMs.compareTo(b.startMs));
    return lines;
  }

  static List<KaraokeLyricLine> _finalizeLineEnds(
    List<KaraokeLyricLine> lines,
  ) {
    if (lines.isEmpty) return const [];
    final out = <KaraokeLyricLine>[];
    for (var i = 0; i < lines.length; i++) {
      final line = lines[i];
      final nextStart = i + 1 < lines.length ? lines[i + 1].startMs : null;
      final naturalEnd = nextStart == null
          ? math.max(line.endMs, line.startMs + 4000)
          : math.max(line.startMs + 1, nextStart);
      out.add(
        KaraokeLyricLine(
          startMs: line.startMs,
          endMs: naturalEnd,
          text: line.text,
          translation: line.translation,
          roman: line.roman,
          words: line.words,
        ),
      );
    }
    return out;
  }

  static Map<int, String> _parseTextByTime(String? lrc) {
    if (lrc == null || lrc.trim().isEmpty) return const {};
    final out = <int, String>{};
    for (final raw in const LineSplitter().convert(lrc.replaceAll('\r', ''))) {
      final line = raw.trim();
      final field = _leadingTimeFieldExp.firstMatch(line);
      if (field == null) continue;
      final text = _stripInlineTags(line.substring(field.end)).trim();
      if (text.isEmpty) continue;
      for (final match in _lineTimeExp.allMatches(field.group(0)!)) {
        final ms = _parseTimeMs(match.group(1)!);
        if (ms != null) out[ms] = text;
      }
    }
    return out;
  }

  static int _matchingMainLineStart(
    Map<int, String> mainLines,
    String text,
    int fallbackStartMs,
  ) {
    final normalizedText = _normalizeLineText(text);
    int? bestStartMs;
    var bestDelta = 1 << 31;
    for (final entry in mainLines.entries) {
      if (_normalizeLineText(entry.value) != normalizedText) continue;
      final delta = (entry.key - fallbackStartMs).abs();
      if (delta < bestDelta) {
        bestDelta = delta;
        bestStartMs = entry.key;
      }
    }
    return bestStartMs ?? fallbackStartMs;
  }

  static String _normalizeLineText(String value) {
    return value.trim().toLowerCase().replaceAll(RegExp(r'\s+'), ' ');
  }

  static String? _nearestLine(Map<int, String> lines, int startMs) {
    if (lines.isEmpty) return null;
    final exact = lines[startMs];
    if (exact != null) return exact;
    int? bestKey;
    var bestDelta = 121;
    for (final key in lines.keys) {
      final delta = (key - startMs).abs();
      if (delta < bestDelta) {
        bestDelta = delta;
        bestKey = key;
      }
    }
    return bestKey == null ? null : lines[bestKey];
  }

  static int? _parseTimeMs(String label) {
    final parts = label.split(':');
    if (parts.isEmpty || parts.length > 3) return null;
    num seconds = 0;
    for (var i = 0; i < parts.length; i++) {
      final exp = parts.length - 1 - i;
      final value = double.tryParse(parts[i]);
      if (value == null) return null;
      seconds += value * _pow60[exp];
    }
    return (seconds * 1000).round();
  }

  static const _pow60 = [1, 60, 3600];
}
