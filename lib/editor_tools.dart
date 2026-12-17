import 'package:flutter/material.dart';
import 'package:flutter_widget_from_html_core/flutter_widget_from_html_core.dart';
import 'package:html/parser.dart' as html;
import 'package:html/dom.dart' as dom;
import 'package:markdown/markdown.dart' as md;

import 'ui_text.dart';

enum FormatAction { bold, italic, quote, list, code, link }

TextEditingValue formatSelection(TextEditingValue value, FormatAction action) {
  final selection = value.selection;
  final start = selection.isValid ? selection.start : value.text.length;
  final end = selection.isValid ? selection.end : start;
  final selected = value.text.substring(start, end);
  final line = start == 0 || value.text[start - 1] == '\n' ? '' : '\n';
  String before = '', after = '', body = selected;
  switch (action) {
    case FormatAction.bold:
      before = after = '**';
    case FormatAction.italic:
      before = after = '*';
    case FormatAction.code:
      if (selected.contains('\n')) {
        before = '${line}```\n';
        after = '\n```\n';
      } else {
        before = after = '`';
      }
    case FormatAction.link:
      before = '[';
      after = '](https://)';
    case FormatAction.quote:
    case FormatAction.list:
      final prefix = action == FormatAction.quote ? '> ' : '- ';
      before = line + prefix;
      body = selected.replaceAll('\n', '\n$prefix');
  }
  final replacement = before + body + after;
  int anchor = start + before.length;
  int extent = anchor + body.length;
  if (action == FormatAction.link && body.isNotEmpty) {
    anchor = extent + 2;
    extent = anchor + 8;
  }
  return TextEditingValue(
    text: value.text.replaceRange(start, end, replacement),
    selection: TextSelection(baseOffset: anchor, extentOffset: extent),
  );
}

// Render only local text and formatting. Draft URLs must never load remote
// resources (including tracking images, raw HTML and embedded media).
String previewMarkup(String source) {
  final root = html.parseFragment(
    md.markdownToHtml(source, extensionSet: md.ExtensionSet.gitHubFlavored),
  );
  const allowed = {
    'p',
    'strong',
    'em',
    'b',
    'i',
    'ul',
    'ol',
    'li',
    'blockquote',
    'code',
    'pre',
    'br',
    'hr',
    'h1',
    'h2',
    'h3',
    'h4',
    'h5',
    'h6',
    'del',
    's',
    'table',
    'thead',
    'tbody',
    'tr',
    'th',
    'td',
  };
  for (final item in root.querySelectorAll('*').reversed) {
    if (item.localName == 'img') {
      final alt = item.attributes['alt'] ?? '';
      item.replaceWith(dom.Text('▧ ${alt.isEmpty ? uiTranslate("图片") : alt}'));
    } else if (!allowed.contains(item.localName)) {
      item.replaceWith(dom.Text(item.text));
    } else {
      item.attributes.clear();
    }
  }
  return root.outerHtml;
}

class DraftPreview extends StatelessWidget {
  final String title, body;
  final bool markdown;
  const DraftPreview({
    super.key,
    required this.title,
    required this.body,
    required this.markdown,
  });
  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const UiText('预览')),
    body: SafeArea(
      child: ListView(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
        children: [
          UiText(
            '本地预览，不加载外部图片。实际排版以论坛为准。',
            style: Theme.of(context).textTheme.bodySmall,
          ),
          const SizedBox(height: 16),
          if (title.trim().isNotEmpty) ...[
            Text(title, style: Theme.of(context).textTheme.titleLarge),
            const Divider(height: 24),
          ],
          if (body.trim().isEmpty)
            const UiText('还没有正文')
          else if (markdown)
            HtmlWidget(previewMarkup(body))
          else
            SelectableText(body),
        ],
      ),
    ),
  );
}

class EditorTools extends StatelessWidget {
  final TextEditingController controller;
  final FocusNode focus;
  final bool markdown, enabled;
  final VoidCallback upload, imageLink;
  const EditorTools({
    super.key,
    required this.controller,
    required this.focus,
    required this.markdown,
    required this.enabled,
    required this.upload,
    required this.imageLink,
  });

  @override
  Widget build(BuildContext context) {
    Widget button(IconData icon, String label, VoidCallback run) => IconButton(
      tooltip: uiTr(context, label),
      icon: Icon(icon, size: 21),
      visualDensity: VisualDensity.compact,
      onPressed: enabled ? run : null,
    );
    Widget format(IconData icon, String label, FormatAction action) =>
        button(icon, label, () {
          focus.requestFocus();
          controller.value = formatSelection(controller.value, action);
        });
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        const Divider(height: 1),
        Row(
          children: [
            Expanded(
              child: SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: Row(
                  children: [
                    button(Icons.add_photo_alternate_outlined, '上传图片', upload),
                    button(Icons.add_link, '图片链接', imageLink),
                    if (markdown) ...[
                      format(Icons.format_bold, '加粗', FormatAction.bold),
                      format(Icons.format_italic, '斜体', FormatAction.italic),
                      format(Icons.format_quote, '引用', FormatAction.quote),
                      format(
                        Icons.format_list_bulleted,
                        '列表',
                        FormatAction.list,
                      ),
                      format(Icons.code, '代码', FormatAction.code),
                      format(Icons.link, '插入链接', FormatAction.link),
                    ],
                  ],
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8),
              child: ValueListenableBuilder<TextEditingValue>(
                valueListenable: controller,
                builder: (context, value, _) => UiText(
                  '${value.text.characters.length} 字',
                  style: Theme.of(context).textTheme.labelSmall,
                ),
              ),
            ),
          ],
        ),
      ],
    );
  }
}
