import 'package:flutter_test/flutter_test.dart';
import 'package:cy_shine_music/core/models/lyric_info.dart';
import 'package:cy_shine_music/features/player/lyric_parser.dart';

void main() {
  group('行内逐字时间标签', () {
    test('每个字前挂 [mm:ss.x] 时拆成词级时间', () {
      final lyrics = KaraokeLyricsParser.parse(
        const LyricInfo(lyric: '[01:02.2]你[01:02.5]好[01:03.0]世[01:03.4]界'),
      );

      expect(lyrics.lines, hasLength(1));
      final line = lyrics.lines.single;
      expect(line.text, '你好世界');
      expect(line.startMs, 62200);
      expect(line.words, hasLength(4));
      expect(line.words.map((w) => w.text).join(), '你好世界');
      expect(line.words[0].startMs, 62200);
      expect(line.words[1].startMs, 62500);
      expect(line.words[2].startMs, 63000);
      expect(line.words[3].startMs, 63400);
    });

    test('副歌重复行不逐字，避免时间错位', () {
      final lyrics = KaraokeLyricsParser.parse(
        const LyricInfo(lyric: '[00:10.0][00:40.0]重[00:10.5]复'),
      );

      expect(lyrics.lines, hasLength(2));
      expect(lyrics.lines[0].text, '重复');
      expect(lyrics.lines[0].words, isEmpty);
      expect(lyrics.lines[1].startMs, 40000);
    });

    test('标签不会被当成正文显示', () {
      final lyrics = KaraokeLyricsParser.parse(
        const LyricInfo(lyric: '[00:01.0]前[00:02.0]后'),
      );
      expect(lyrics.lines.single.text, '前后');
      expect(lyrics.lines.single.text.contains('['), isFalse);
    });
  });

  group('原有格式不回归', () {
    test('API 的相对偏移逐字仍然优先', () {
      final lyrics = KaraokeLyricsParser.parse(
        const LyricInfo(
          lyric: '[00:10.00]你好',
          lxlyric: '[00:10.00]<0,500>你<500,500>好',
        ),
      );

      final line = lyrics.lines.single;
      expect(line.text, '你好');
      expect(line.words, hasLength(2));
      expect(line.words[0].startMs, 10000);
      expect(line.words[1].startMs, 10500);
    });

    test('普通逐行歌词仍按行展示', () {
      final lyrics = KaraokeLyricsParser.parse(
        const LyricInfo(lyric: '[00:05.00]第一行\n[00:09.00]第二行'),
      );
      expect(lyrics.lines, hasLength(2));
      expect(lyrics.lines.first.words, isEmpty);
    });

    test('翻译轨里的行内标签会被剥掉', () {
      final lyrics = KaraokeLyricsParser.parse(
        const LyricInfo(lyric: '[00:10.0]你好', tlyric: '[00:10.0]Hello'),
      );
      expect(lyrics.lines.single.translation, 'Hello');
    });
  });

  group('按时间码定位当前句', () {
    final lyrics = KaraokeLyricsParser.parse(
      const LyricInfo(lyric: '[00:05.00]第一行\n[00:09.00]第二行'),
    );

    test('前奏阶段没有当前句', () {
      expect(lyrics.lineAt(const Duration(seconds: 2)), isNull);
    });

    test('落在一句之内就是这一句', () {
      final at = lyrics.lineAt(const Duration(seconds: 6))!;
      expect(lyrics.lines[at.index].text, '第一行');
      expect(at.ended, isFalse);
    });

    test('过了最后一句标记为已唱完', () {
      final at = lyrics.lineAt(const Duration(seconds: 30))!;
      expect(lyrics.lines[at.index].text, '第二行');
      expect(at.ended, isTrue);
    });

    test('空歌词返回空', () {
      expect(
        const KaraokeLyrics([]).lineAt(const Duration(seconds: 3)),
        isNull,
      );
    });
  });
}
