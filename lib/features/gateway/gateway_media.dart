/// 网关曲目 → App 模型的转换。
///
/// 实现已移到 `core/gateway/gateway_track_mapper.dart`：数据层也要用，
/// 而 core 不能反向依赖 features。这里保留 export，原有 import 不用改。
library;

export '../../core/gateway/gateway_track_mapper.dart';
