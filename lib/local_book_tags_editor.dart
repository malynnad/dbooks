import 'package:flutter/material.dart';

import 'app_ui.dart';
import 'book_tag_catalog.dart';
import 'local_book_edit_widgets.dart';

/// Edits a caller-owned draft. Only the book editor's Save persists these tags.
class LocalBookTagsEditor extends StatefulWidget {
  const LocalBookTagsEditor({
    super.key,
    required this.value,
    required this.onChanged,
    this.availableTags = const [],
    this.enabled = true,
    this.reduceMotion = false,
  });

  final List<String> value;
  final ValueChanged<List<String>> onChanged;
  final Iterable<String> availableTags;
  final bool enabled, reduceMotion;

  @override
  State<LocalBookTagsEditor> createState() => _LocalBookTagsEditorState();
}

class _LocalBookTagsEditorState extends State<LocalBookTagsEditor> {
  final _custom = TextEditingController();
  String? _error;

  @override
  void dispose() {
    _custom.dispose();
    super.dispose();
  }

  void _change(Iterable<String> value) {
    try {
      final tags = decodeBookTags(normalizeBookTags(value));
      widget.onChanged(tags);
      setState(() => _error = null);
    } on FormatException catch (error) {
      setState(() => _error = error.message);
    }
  }

  void _add() {
    _change([...widget.value, _custom.text]);
    if (_error == null) _custom.clear();
  }

  @override
  Widget build(BuildContext context) {
    final chosen = widget.value.map(bookTagKey).toSet();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(
              child: AppText(
                widget.value.isEmpty ? '标签' : '标签 · ${widget.value.length}',
                style: const TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ],
        ),
        if (widget.value.isNotEmpty) ...[
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 6,
            children: [
              for (final tag in widget.value)
                GlassTextButton(
                  key: ValueKey('local-tag-$tag'),
                  compact: true,
                  selected: true,
                  onPressed: !widget.enabled
                      ? null
                      : () => _change(
                          widget.value.where(
                            (value) => bookTagKey(value) != bookTagKey(tag),
                          ),
                        ),
                  child: AppText(tag, style: const TextStyle(fontSize: 14)),
                ),
            ],
          ),
        ],
        const SizedBox(height: 16),
        Row(
          crossAxisAlignment: CrossAxisAlignment.end,
          children: [
            Expanded(
              child: LocalBookEditField(
                label: '自定义标签',
                placeholder: '输入标签，多个用逗号分隔',
                controller: _custom,
                inputKey: const ValueKey('local-tag-custom'),
                enabled: widget.enabled,
                onChanged: (_) => setState(() {}),
                onSubmitted: (_) => _add(),
              ),
            ),
            const SizedBox(width: 10),
            GlassTextButton(
              key: const ValueKey('local-tag-add'),
              compact: true,
              onPressed: !widget.enabled || _custom.text.trim().isEmpty
                  ? null
                  : _add,
              child: const AppText('添加'),
            ),
          ],
        ),
        if (_error case final error?) ...[
          const SizedBox(height: 8),
          AppText(
            error,
            style: TextStyle(color: Theme.of(context).colorScheme.error),
          ),
        ],
      ],
    );
  }
}
