import 'dart:async';

import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';

import 'app_interactions.dart';
import 'app_ui.dart';
import 'feature_pages.dart';
import 'font_settings_page.dart';
import 'library_state.dart';
import 'reader_preferences.dart';
import 'setting_menu.dart';

/// Reading layout shared by the Windows readers (native PDF and WebView2
/// foliate): page spread, font size, line height and the reader typeface.
class ReaderDisplayPage extends StatelessWidget {
  const ReaderDisplayPage({super.key, required this.state});
  final LibraryState state;

  Widget _label(BuildContext context, String title, String value) => Row(
    children: [
      Expanded(
        child: AppText(
          title,
          style: const TextStyle(fontWeight: FontWeight.w600),
        ),
      ),
      AppText(
        value,
        style: TextStyle(
          color: Theme.of(context).colorScheme.onSurfaceVariant,
          fontFeatures: const [FontFeature.tabularFigures()],
        ),
      ),
    ],
  );

  @override
  Widget build(BuildContext context) => ArchiveFeaturePage(
    title: '阅读排版',
    code: 'READING / TYPOGRAPHY',
    child: AnimatedBuilder(
      animation: state.settingsChanges,
      builder: (context, _) {
        final fontSize = state.fontSize;
        final lineHeight = state.lineHeight;
        return Align(
          alignment: Alignment.topCenter,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 680),
            child: ListView(
              key: const PageStorageKey('reader-display'),
              padding: featurePadding(context).add(
                EdgeInsets.only(
                  left: MediaQuery.paddingOf(context).left,
                  right: MediaQuery.paddingOf(context).right,
                ),
              ),
              children: [
                sectionHeader(
                  context,
                  '分页方式',
                  'PDF · EPUB · MOBI · AZW3 · TXT',
                ),
                const SizedBox(height: 14),
                ContentPanel(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      GlassSettingMenu<ReaderSpread>(
                        key: const ValueKey('reader-spread'),
                        icon: CupertinoIcons.book,
                        label: '单双页',
                        value: state.readerSpread,
                        options: {
                          for (final spread in ReaderSpread.values)
                            spread: spread.label,
                        },
                        reduceMotion: state.reduceMotion,
                        onChanged: (value) => state.setReaderSpread(value),
                      ),
                      const SizedBox(height: 12),
                      AppText(
                        '“自动”在窗口宽度达到 ${readerAutoSpreadMinWidth.round()} 时并排显示两页，否则单页。',
                        style: TextStyle(
                          fontSize: 12,
                          height: 1.6,
                          color: Theme.of(
                            context,
                          ).colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 24),
                sectionHeader(
                  context,
                  '文字排版',
                  'EPUB · MOBI · AZW3 · TXT（PDF 保持原版式）',
                ),
                const SizedBox(height: 14),
                ContentPanel(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      _label(context, '字号', '${fontSize.round()}'),
                      AppControls.slider(
                        context,
                        key: const ValueKey('reader-font-size'),
                        value: fontSize,
                        min: minimumReaderFontSize,
                        max: maximumReaderFontSize,
                        divisions:
                            (maximumReaderFontSize - minimumReaderFontSize)
                                .round(),
                        onChanged: (value) => unawaited(
                          state.setFontSize(value, persist: false),
                        ),
                        onChangeEnd: (value) =>
                            unawaited(state.setFontSize(value)),
                      ),
                      const Divider(height: 22),
                      _label(context, '行距', lineHeight.toStringAsFixed(2)),
                      AppControls.slider(
                        context,
                        key: const ValueKey('reader-line-height'),
                        value: lineHeight,
                        min: 1.3,
                        max: 2.2,
                        divisions: 18,
                        onChanged: (value) => unawaited(
                          state.setLineHeight(
                            (value * 20).round() / 20,
                            persist: false,
                          ),
                        ),
                        onChangeEnd: (value) => unawaited(
                          state.setLineHeight((value * 20).round() / 20),
                        ),
                      ),
                      const Divider(height: 22),
                      JellyTapSurface(
                        key: const ValueKey('reader-typeface'),
                        onTap: () => pushNovelPage<void>(
                          context,
                          FontSettingsPage(state: state, readerOnly: true),
                          reduceMotion: state.reduceMotion,
                        ),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(vertical: 10),
                          child: Row(
                            children: [
                              const ArchiveIcon(
                                CupertinoIcons.textformat,
                                size: 21,
                              ),
                              const SizedBox(width: 12),
                              const Expanded(
                                child: AppText(
                                  '阅读字体',
                                  style: TextStyle(
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              ),
                              const SizedBox(width: 12),
                              Flexible(
                                child: AppText(
                                  state.fontLabel(state.readerTypeface),
                                  maxLines: 1,
                                  softWrap: false,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: 13,
                                    color: Theme.of(
                                      context,
                                    ).colorScheme.onSurfaceVariant,
                                  ),
                                ),
                              ),
                              const SizedBox(width: 8),
                              const ArchiveIcon(
                                CupertinoIcons.chevron_forward,
                                size: 14,
                              ),
                            ],
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 12),
                AppText(
                  '文字排版在重新打开书籍后生效。',
                  style: TextStyle(
                    fontSize: 12,
                    height: 1.6,
                    color: Theme.of(context).colorScheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
        );
      },
    ),
  );
}
