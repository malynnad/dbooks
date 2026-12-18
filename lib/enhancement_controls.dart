/// 占位：听书设置面板。原实现接 ListeningController，单机版直接显示"听书未启用"。
library;

import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';

import 'app_ui.dart';
import 'enhancement.dart';

class ListeningEnhancementSettings extends StatelessWidget {
  const ListeningEnhancementSettings({
    super.key,
    required this.enhancement,
    required this.onChanged,
  });
  final ListeningEnhancement enhancement;
  final ValueChanged<ListeningEnhancementPreference> onChanged;

  @override
  Widget build(BuildContext context) => const SizedBox.shrink();
}

class ListeningSettingsPanel extends StatelessWidget {
  const ListeningSettingsPanel({
    super.key,
    required this.value,
    required this.onChanged,
  });
  final Object value;
  final ValueChanged<Object> onChanged;

  @override
  Widget build(BuildContext context) => const SizedBox.shrink();
}
