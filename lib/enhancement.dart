/// 占位：enhancement / enhancement_controls。
/// 原实现给听书加语速增强、情绪调权；单机版关闭，保留接口避免 import 崩溃。
library;

class ListeningEnhancement {
  const ListeningEnhancement({
    this.speedBoost = 1.0,
    this.emotion = 0.0,
  });
  final double speedBoost;
  final double emotion;

  Map<String, dynamic> toJson() => {
        'speedBoost': speedBoost,
        'emotion': emotion,
      };

  factory ListeningEnhancement.fromJson(Map<String, dynamic> v) =>
      ListeningEnhancement(
        speedBoost: (v['speedBoost'] as num?)?.toDouble() ?? 1.0,
        emotion: (v['emotion'] as num?)?.toDouble() ?? 0.0,
      );

  /// audio_output.dart 会读取当前偏好。
  ListeningEnhancementPreference get preference =>
      ListeningEnhancementPreference(value: this);

  /// ListeningController 初始化 / audio session 切换时调用。
  Future<void> configure(
    ListeningEnhancementPreference preference, {
    dynamic audioSessionId,
  }) async {
    // 占位：单机版直接忽略增强。
  }

  /// setEnhancement 时异步写回。
  Future<void> setPreference(ListeningEnhancementPreference preference) async {
    // 占位：单机版直接忽略。
  }

  /// controller.dispose() 时调用。
  Future<void> dispose() async {
    // 占位。
  }
}

class ListeningEnhancementPreference {
  const ListeningEnhancementPreference({ListeningEnhancement? value})
      : value = value ?? const ListeningEnhancement();
  final ListeningEnhancement value;

  Map<String, dynamic> toJson() => value.toJson();

  /// 接受 [Map] 以兼容 jsonDecode 返回的 Map<dynamic, dynamic>。
  factory ListeningEnhancementPreference.fromJson(Map v) =>
      ListeningEnhancementPreference(
        value: ListeningEnhancement.fromJson(
          Map<String, dynamic>.from(v as Map),
        ),
      );
}
