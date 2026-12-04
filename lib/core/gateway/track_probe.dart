/// 一首歌的可播性结论。
///
/// 三态而不是布尔：`dead` 才代表「确实没音源」，可以标灰并自动跳过；
/// `unknown` 是限流、弱网、超时，**不能**标灰——否则用户当天再也点不进去。
enum TrackProbeState { ok, dead, unknown }

class TrackProbeResult {
  const TrackProbeResult({
    required this.state,
    this.reason = '',
    this.bitrate = '',
    this.switchedFrom = '',
  });

  final TrackProbeState state;

  /// 上游给的失败原因（not_found / rate_limited …），只用于日志与排查。
  final String reason;

  final String bitrate;

  /// 非空表示原平台没源，播放会换到这个平台。
  final String switchedFrom;

  bool get isOk => state == TrackProbeState.ok;
  bool get isDead => state == TrackProbeState.dead;

  static TrackProbeState stateFrom(String? raw) {
    return switch (raw) {
      'ok' => TrackProbeState.ok,
      'dead' => TrackProbeState.dead,
      _ => TrackProbeState.unknown,
    };
  }

  factory TrackProbeResult.fromJson(Map<String, dynamic> json) {
    return TrackProbeResult(
      state: stateFrom(json['state'] as String?),
      reason: (json['reason'] as String?) ?? '',
      bitrate: (json['bitrate'] as String?) ?? '',
      switchedFrom: (json['switchedFrom'] as String?) ?? '',
    );
  }
}
