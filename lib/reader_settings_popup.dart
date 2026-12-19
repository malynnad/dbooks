import 'dart:async';

import 'package:flutter/material.dart';

import 'app_typography.dart';
import 'font_catalog.dart';
import 'library_state.dart';
import 'user_fonts.dart';

const _paper = Color(0xFFFAF8F3);
const _ink = Color(0xFF2B2723);
const _muted = Color(0xFF6B665E);

/// Compact font chooser for the EPUB/MOBI reader. Reader settings themselves
/// live in the in-page panel of reader.html (and its PDF mirror), so only the
/// font picker needs a native Flutter dialog above WebView2.
Future<bool> showReaderFontPopup(
  BuildContext context,
  LibraryState state, {
  int? bookId,
}) async {
  final changed = await showDialog<bool>(
    context: context,
    barrierColor: Colors.black.withValues(alpha: .16),
    builder: (context) =>
        _ReaderFontDialog(state: state, bookId: bookId),
  );
  return changed ?? false;
}

BoxDecoration _panelDecoration() => BoxDecoration(
  color: _paper,
  borderRadius: BorderRadius.circular(16),
  border: Border.all(color: Colors.black.withValues(alpha: .08)),
  boxShadow: [
    BoxShadow(
      color: Colors.black.withValues(alpha: .18),
      blurRadius: 30,
      offset: const Offset(0, 10),
    ),
  ],
);

class _CloseButton extends StatelessWidget {
  const _CloseButton({required this.onTap});

  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(16),
      child: const Padding(
        padding: EdgeInsets.all(4),
        child: Icon(Icons.close, size: 18, color: _muted),
      ),
    );
  }
}

class _ReaderFontDialog extends StatefulWidget {
  const _ReaderFontDialog({required this.state, this.bookId});

  final LibraryState state;
  final int? bookId;

  @override
  State<_ReaderFontDialog> createState() => _ReaderFontDialogState();
}

class _ReaderFontDialogState extends State<_ReaderFontDialog> {
  String? _busyId;
  String? _error;

  List<String> get _options {
    final fonts = widget.state.fonts;
    return [
      followAppFont,
      AppTypeface.system.name,
      ...fonts.fonts.map((font) => font.id),
      ...downloadableFonts
          .where((font) => fonts.available(font.id))
          .map((font) => font.id),
      ...downloadableFonts
          .where((font) => !fonts.available(font.id))
          .map((font) => font.id),
    ];
  }

  Future<void> _pick(String id) async {
    if (_busyId != null) return;
    final state = widget.state;
    final download = downloadableFont(id);
    setState(() {
      _busyId = id;
      _error = null;
    });
    try {
      if (download != null && !state.fonts.available(id)) {
        await state.downloadReadingFont(id);
      }
      await state.setReaderTypeface(id, bookId: widget.bookId);
      if (mounted) Navigator.of(context).pop(true);
    } catch (e) {
      if (mounted) {
        setState(() {
          _busyId = null;
          _error = e is FormatException ? e.message : '字体操作未完成，请重试';
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final state = widget.state;
    final selected = state.readerTypefaceFor(widget.bookId);
    return Dialog(
      backgroundColor: Colors.transparent,
      elevation: 0,
      insetPadding: const EdgeInsets.all(24),
      child: Container(
        width: 320,
        constraints: const BoxConstraints(maxHeight: 430),
        padding: const EdgeInsets.fromLTRB(16, 14, 16, 12),
        decoration: _panelDecoration(),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                const Expanded(
                  child: Text(
                    '阅读字体',
                    style: TextStyle(
                      color: _ink,
                      fontSize: 14,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                _CloseButton(onTap: () => Navigator.of(context).pop(false)),
              ],
            ),
            const SizedBox(height: 8),
            Flexible(
              child: ListView(
                shrinkWrap: true,
                padding: EdgeInsets.zero,
                children: [
                  for (final id in _options)
                    _FontOptionRow(
                      label: state.fontLabel(id),
                      selected: selected == id,
                      busy: _busyId == id,
                      downloading: downloadableFont(id) != null &&
                          !state.fonts.available(id),
                      onTap: () => unawaited(_pick(id)),
                    ),
                ],
              ),
            ),
            if (_error case final message?)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Text(
                  message,
                  style: const TextStyle(color: Color(0xFFB3261E), fontSize: 12),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _FontOptionRow extends StatelessWidget {
  const _FontOptionRow({
    required this.label,
    required this.selected,
    required this.busy,
    required this.downloading,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final bool busy;
  final bool downloading;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(8),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 10),
        child: Row(
          children: [
            Expanded(
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: _ink,
                  fontSize: 13,
                  fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
                ),
              ),
            ),
            if (busy)
              const SizedBox(
                width: 15,
                height: 15,
                child: CircularProgressIndicator(strokeWidth: 2, color: _ink),
              )
            else if (downloading)
              const Icon(Icons.arrow_downward, size: 15, color: _muted)
            else if (selected)
              const Icon(Icons.check, size: 16, color: _ink),
          ],
        ),
      ),
    );
  }
}
