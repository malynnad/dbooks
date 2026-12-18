/// 占位：自定义 TTS 引擎。原实现支持 edge-tts / system TTS / 第三方引擎热切换。
/// 单机版 fallback 到 Flutter 自带的 SystemTTS，不做自定义协议。
library;

import 'dart:io';

import 'listening/models.dart' show ListeningSource, SpeechVoice;

class CustomSpeechConfig {
  const CustomSpeechConfig({
    required this.namespace,
    required this.voiceId,
    required this.locale,
  });
  final String namespace;
  final String voiceId;
  final String locale;

  /// listening/widgets.dart 通过 config.voice 读取。
  SpeechVoice get voice => SpeechVoice(
        id: voiceId,
        label: voiceId,
        source: ListeningSource.custom,
        locale: locale,
      );
}

class CustomSpeechClient {
  const CustomSpeechClient();

  /// 占位：单机版不支持合成，返回空字节让调用方写入失败。
  Future<List<int>> synthesize(
    String text,
    CustomSpeechConfig config,
    Object cancellation,
  ) async =>
      const [];
}

class CustomSpeechSettings {
  const CustomSpeechSettings({
    this.enabled = false,
    this.provider = 'system',
    this.voice = 'default',
    this.rate = 1.0,
    this.pitch = 1.0,
    this.namespace,
    this.voiceId,
    this.locale,
  });
  final bool enabled;
  final String provider, voice;
  final double rate, pitch;
  final String? namespace;
  final String? voiceId;
  final String? locale;

  /// cache.dart / widgets.dart 通过 config 拿 namespace/voiceId/locale。
  CustomSpeechConfig? get config {
    if (!enabled) return null;
    final ns = namespace;
    final vid = voiceId;
    final loc = locale;
    if (ns == null || vid == null || loc == null) return null;
    return CustomSpeechConfig(namespace: ns, voiceId: vid, locale: loc);
  }

  Map<String, dynamic> toJson() => {
        'enabled': enabled,
        'provider': provider,
        'voice': voice,
        'rate': rate,
        'pitch': pitch,
        'namespace': namespace,
        'voiceId': voiceId,
        'locale': locale,
      };

  factory CustomSpeechSettings.fromJson(Map<String, dynamic> v) =>
      CustomSpeechSettings(
        enabled: v['enabled'] == true,
        provider: v['provider'] as String? ?? 'system',
        voice: v['voice'] as String? ?? 'default',
        rate: (v['rate'] as num?)?.toDouble() ?? 1.0,
        pitch: (v['pitch'] as num?)?.toDouble() ?? 1.0,
        namespace: v['namespace'] as String?,
        voiceId: v['voiceId'] as String?,
        locale: v['locale'] as String?,
      );

  /// main.dart 启动时调用；单机版无持久化。
  Future<void> load() async {
    // 占位：不做任何事。
  }
}
