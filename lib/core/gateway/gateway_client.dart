import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../api/dio_factory.dart';
import '../storage/settings_store.dart';
import 'gateway_config.dart';
import 'gateway_models.dart';

/// 网关错误分类。
///
/// 分成这几种而不是只抛一段文本，是因为界面要给出不同的下一步：
/// 令牌错要引导去设置页，网关版本旧要提示升级镜像，连不上要检查地址。
enum GatewayErrorKind {
  /// 还没填地址或令牌。
  notConfigured,

  /// 401：令牌不对。
  unauthorized,

  /// 404：网关版本过旧（接口不存在），或地址指到了别的服务。
  notFound,

  /// 网关活着但上游 music-dl 不可用或登录态失效。
  upstreamUnavailable,

  /// 连不上：DNS、超时、隧道断开、证书问题。
  network,

  /// 网关返回了无法解析的内容。
  invalidResponse,

  /// 其他服务端错误。
  server,
}

class GatewayException implements Exception {
  const GatewayException(
    this.kind,
    this.message, {
    this.statusCode,
    this.requestId,
  });

  final GatewayErrorKind kind;
  final String message;
  final int? statusCode;

  /// 网关为每个请求生成的 id，排查时拿它去 NAS 日志里搜最快。
  final String? requestId;

  /// 直接展示给用户的一句话，必要时带排查提示。
  String get displayMessage {
    final suffix = requestId == null ? '' : '（请求号 $requestId）';
    return '$message$suffix';
  }

  @override
  String toString() => 'GatewayException($kind): $message';
}

class GatewayClient {
  GatewayClient(
    this.config, {
    NetworkAdapterMode adapterMode = NetworkAdapterMode.system,
  }) : _dio = _buildDio(config, adapterMode);

  final GatewayConfig config;
  final Dio _dio;

  String get baseUrl => config.baseUrl;

  /// 把网关返回的相对封面路径拼成可请求的绝对地址。
  ///
  /// 封面接口要求 Bearer 令牌，`Image.network` 带不了请求头，
  /// 所以调用方必须用 [imageHeaders]，否则只会拿到 401。
  String? coverUrl(String? path) {
    if (path == null || path.isEmpty) return null;
    if (path.startsWith('http://') || path.startsWith('https://')) return path;
    return '$baseUrl$path';
  }

  Map<String, String> get imageHeaders => {
    'Authorization': 'Bearer ${config.token}',
  };

  Future<GatewayHealth> health() async {
    final json = await _getJson('/healthz');
    return GatewayHealth.fromJson(json);
  }

  Future<NasTrackPage> libraryTracks({
    int offset = 0,
    int limit = 100,
    String? query,
    String? sort,
  }) async {
    final params = <String, dynamic>{'offset': offset, 'limit': limit};
    final keyword = query?.trim();
    if (keyword != null && keyword.isNotEmpty) params['q'] = keyword;
    if (sort != null && sort.isNotEmpty) params['sort'] = sort;

    final json = await _getJson('/api/library/tracks', query: params);
    return NasTrackPage.fromJson(json);
  }

  Future<NasPlayInfo> playUrl(String trackId) async {
    final json = await _getJson(
      '/api/play/local/${Uri.encodeComponent(trackId)}',
    );
    return NasPlayInfo.fromJson(json);
  }

  /// 优先用自己配置的地址 + 相对路径，而不是网关推断的绝对地址。
  ///
  /// 网关靠反代的 `X-Forwarded-Proto` 判断协议；反代漏配时它会拼出
  /// `http://`，iOS 的 ATS 会直接拒绝。用用户亲手填的地址永远不会有这个问题。
  String streamUri(NasPlayInfo info) {
    if (info.path.isNotEmpty) return '$baseUrl${info.path}';
    return info.url;
  }

  Future<Map<String, dynamic>> _getJson(
    String path, {
    Map<String, dynamic>? query,
  }) async {
    final Response<dynamic> response;
    try {
      response = await _dio.get<dynamic>(
        path,
        queryParameters: query,
        options: Options(
          headers: {'Authorization': 'Bearer ${config.token}'},
          // 自己判断状态码，才能读到错误体里的 code/message/requestId。
          validateStatus: (_) => true,
        ),
      );
    } on DioException catch (error) {
      throw _mapDioError(error);
    }

    final status = response.statusCode ?? 0;
    final data = response.data;

    if (status == 401) {
      throw const GatewayException(
        GatewayErrorKind.unauthorized,
        '令牌不正确，请到设置里重新填写网关令牌',
        statusCode: 401,
      );
    }
    if (status == 404) {
      throw const GatewayException(
        GatewayErrorKind.notFound,
        '网关没有这个接口，可能是镜像版本过旧',
        statusCode: 404,
      );
    }
    if (status < 200 || status >= 300) {
      throw _mapErrorBody(status, data);
    }

    if (data is Map<String, dynamic>) return data;
    if (data is Map) return Map<String, dynamic>.from(data);

    throw const GatewayException(
      GatewayErrorKind.invalidResponse,
      '网关返回的数据格式不正确',
    );
  }

  GatewayException _mapErrorBody(int status, Object? data) {
    String? message;
    String? requestId;
    if (data is Map) {
      final error = data['error'];
      if (error is Map) {
        message = (error['message'] as String?)?.trim();
        requestId = (error['requestId'] as String?)?.trim();
      }
    }
    if (message == null || message.isEmpty) {
      message = '网关返回 $status';
    }
    return GatewayException(
      GatewayErrorKind.server,
      message,
      statusCode: status,
      requestId: requestId,
    );
  }

  GatewayException _mapDioError(DioException error) {
    switch (error.type) {
      case DioExceptionType.connectionTimeout:
      case DioExceptionType.sendTimeout:
      case DioExceptionType.receiveTimeout:
        return const GatewayException(
          GatewayErrorKind.network,
          '连接网关超时，检查网络或 NAS 是否在线',
        );
      case DioExceptionType.connectionError:
        return const GatewayException(
          GatewayErrorKind.network,
          '连不上网关，检查地址是否写对、隧道是否在线',
        );
      case DioExceptionType.badCertificate:
        return const GatewayException(GatewayErrorKind.network, '网关证书校验失败');
      case DioExceptionType.cancel:
        return const GatewayException(GatewayErrorKind.network, '请求已取消');
      // 其余（badResponse / transformTimeout / unknown）都归到网络层：
      // 不逐项列举是为了不被 dio 新增的枚举值卡住编译。
      default:
        return GatewayException(
          GatewayErrorKind.network,
          error.message ?? '网络请求失败',
        );
    }
  }

  void close() => _dio.close(force: true);

  static Dio _buildDio(GatewayConfig config, NetworkAdapterMode adapterMode) {
    return createDio(
      BaseOptions(
        baseUrl: config.baseUrl,
        connectTimeout: const Duration(seconds: 10),
        receiveTimeout: const Duration(seconds: 20),
        // 列表首次请求要让网关去上游拉全库，1128 首约 1 秒，
        // 但冷启动上游慢时可能到数秒，给足余量。
        sendTimeout: const Duration(seconds: 10),
        responseType: ResponseType.json,
        headers: const {'Accept': 'application/json'},
      ),
      adapterMode: adapterMode,
    );
  }
}

/// 用任意一份配置探测连通性，供设置页"测试连接"使用。
///
/// 独立于 [gatewayClientProvider]，因为此时配置还没保存，
/// 甚至可能是错的 —— 探测失败不能让全局状态变脏。
Future<GatewayHealth> probeGateway(GatewayConfig config) async {
  final client = GatewayClient(config);
  try {
    return await client.health();
  } finally {
    client.close();
  }
}

final gatewayClientProvider = Provider<GatewayClient?>((ref) {
  final config = ref.watch(gatewayConfigProvider).valueOrNull;
  if (config == null || !config.isConfigured) return null;

  final adapterMode = ref.watch(
    settingsProvider.select((settings) => settings.networkAdapterMode),
  );
  final client = GatewayClient(config, adapterMode: adapterMode);
  ref.onDispose(client.close);
  return client;
});
