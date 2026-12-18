import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';

import 'app_interactions.dart';
import 'app_ui.dart';
import 'library_state.dart';

/// 占位：阅读报告页。原实现会基于统计生成一份可分享的 PDF 报告。
class ReadingReportPage extends StatelessWidget {
  const ReadingReportPage({
    super.key,
    required this.state,
    this.repository,
    this.now,
    this.initialRange,
  });
  final LibraryState state;
  final dynamic repository;
  final DateTime? now;
  final dynamic initialRange;

  @override
  Widget build(BuildContext context) => Scaffold(
        body: Atmosphere(
          child: GlassHeaderLayout(
        header: ArchiveHeaderBar(
          leading: GlassIconButton(
            icon: CupertinoIcons.back,
            label: '返回',
            onPressed: () => Navigator.pop(context),
          ),
          title: const ArchiveRouteTitle(
            title: '阅读报告',
            code: '02 / READING REPORT',
          ),
        ),
        body: ListView(
          padding: EdgeInsets.fromLTRB(
            24,
            MediaQuery.paddingOf(context).top + FrostedHeader.toolbarHeight + 24,
            24,
            MediaQuery.paddingOf(context).bottom + 32,
          ),
          children: const [
            ContentPanel(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  AppText(
                    '此功能待接入完整统计数据后启用。',
                    style: TextStyle(height: 1.7),
                  ),
                  SizedBox(height: 12),
                  AppText(
                    '单机版已保留阅读时长、书籍完成度、书签位置三类数据；'
                    '当前简化版本先让应用能编译，后续会补齐 PDF 导出链路。',
                    style: TextStyle(height: 1.6),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
        ),
      );
}
