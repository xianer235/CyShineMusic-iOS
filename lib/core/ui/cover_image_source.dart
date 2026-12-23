class CoverImageSource {
  const CoverImageSource._();

  static String? normalizeUrl(String? raw, {int? size}) {
    if (raw == null) return null;
    var url = raw.trim();
    if (url.isEmpty) return url;

    if (url.startsWith('/data/oss/')) {
      url = 'https://d.musicapp.migu.cn$url';
    }

    final candidate = url.startsWith('//') ? 'http:$url' : url;
    final parsed = Uri.tryParse(candidate);
    final host = parsed?.host.toLowerCase() ?? '';
    // 第三方图床里只有酷我 kwcdn 没有可用 TLS；其余一律升 https。
    // 但「自己填的服务器」不算第三方：网关常见形态就是 IP:端口 或带端口的
    // 明文 http，强行升 https 会把封面全变成 404/握手失败。
    final keepHttp =
        host == 'kwcdn.kuwo.cn' ||
        host.endsWith('.kwcdn.kuwo.cn') ||
        _isSelfHosted(parsed);
    if (url.startsWith('//')) {
      url = '${keepHttp ? 'http' : 'https'}:$url';
    } else if (url.startsWith('http://') && !keepHttp) {
      url = url.replaceFirst('http://', 'https://');
    }
    if (size != null && url.contains('music.126.net')) {
      final dimension = RegExp(r'([?&])param=\d+y\d+');
      if (dimension.hasMatch(url)) {
        url = url.replaceFirstMapped(
          dimension,
          (match) => '${match[1]}param=${size}y$size',
        );
      } else {
        final sep = url.contains('?') ? '&' : '?';
        url = '$url${sep}param=${size}y$size';
      }
    }
    if (size != null && (host == 'kuwo.cn' || host.endsWith('.kuwo.cn'))) {
      url = url.replaceFirstMapped(
        RegExp(r'/star/(albumcover|starheads)/\d+/'),
        (match) => '/star/${match[1]}/$size/',
      );
    }
    if (size != null && (host == 'kugou.com' || host.endsWith('.kugou.com'))) {
      url = url
          .replaceAll('{size}', '$size')
          .replaceFirstMapped(
            RegExp(r'/(stdmusic|softhead)/\d+/'),
            (match) => '/${match[1]}/$size/',
          );
    }
    if (size != null && host == 'y.gtimg.cn') {
      final qqSize = size <= 300 ? 300 : (size <= 500 ? 500 : 800);
      url = url.replaceFirstMapped(
        RegExp(r'/T002R\d+x\d+M000'),
        (match) => '/T002R${qqSize}x${qqSize}M000',
      );
    }
    return url;
  }

  static bool isUsableUrl(String? raw, {int? size}) {
    final normalized = normalizeUrl(raw, size: size);
    if (normalized == null || normalized.isEmpty) return false;
    final uri = Uri.tryParse(normalized);
    return uri != null &&
        (uri.scheme == 'http' || uri.scheme == 'https') &&
        uri.host.isNotEmpty;
  }

  static Map<String, String>? headersFor(String? url) {
    if (url == null || !url.contains('music.126.net')) return null;
    return const {
      'User-Agent':
          'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 '
          '(KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36',
      'Referer': 'https://music.163.com/',
    };
  }
}

/// 是否是「用户自己搭的服务」地址（网关封面/音频流），不该被改成 https。
///
/// 判据三条任一成立即可：IP 字面量、带非 443 端口、路径是网关代理接口。
bool _isSelfHosted(Uri? uri) {
  if (uri == null) return false;
  final host = uri.host.toLowerCase();
  if (host.contains(':')) return true; // IPv6
  if (RegExp(r'^\d{1,3}(\.\d{1,3}){3}$').hasMatch(host)) return true;
  if (uri.hasPort && uri.port != 443) return true;
  return uri.path.startsWith('/api/cover') || uri.path.startsWith('/api/stream');
}
