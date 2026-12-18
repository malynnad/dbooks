/// 占位：自定义 TTS 设置页面。
library;

import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';

import 'app_ui.dart';
import 'custom_tts.dart';

class CustomSpeechPage extends StatelessWidget {
  const CustomSpeechPage({
    super.key,
    required this.settings,
    required this.controller,
  });
  final CustomSpeechSettings settings;
  final Object controller;

  @override
  Widget build(BuildContext context) => Scaffold(
        body: SafeArea(
          child: Center(
            child: AppText('自定义 TTS 暂不可用，请使用系统 TTS'),
          ),
        ),
      );
}
