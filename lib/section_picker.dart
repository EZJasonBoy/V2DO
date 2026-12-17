import 'ui_text.dart';

import 'package:flutter/material.dart';

import 'forum.dart';
import 'reader_store.dart';
import 'session.dart';
import 'main.dart' show authenticate;

class SectionPicker extends StatefulWidget {
  final Forum forum;
  const SectionPicker(this.forum, {super.key});
  @override
  State<SectionPicker> createState() => _SectionPickerState();
}

class _SectionPickerState extends State<SectionPicker> {
  late String kind = widget.forum.discourse ? 'category' : 'node';
  late Future<List<ForumSection>> future = widget.forum.sections(kind);
  String search = '';
  late final scope = readerScope(widget.forum);
  final store = ReaderStore.instance;
  List<ForumSection> get pins => store.pins(scope);
  void save(List<ForumSection> items) {
    if (scope != readerScope(widget.forum)) {
      Navigator.pop(context);
      return;
    }
    store.setPins(scope, items);
    setState(() {});
  }

  void toggle(ForumSection s) {
    final items = pins.toList();
    if (items.any(s.matches)) {
      items.removeWhere(s.matches);
    } else {
      items.add(s);
    }
    save(items);
  }

  Widget pin(ForumSection s) {
    final selected = pins.any(s.matches);
    return IconButton(
      tooltip: uiTr(context, selected ? '取消固定' : '固定到首页'),
      icon: Icon(
        selected ? Icons.push_pin : Icons.push_pin_outlined,
        size: 19,
        color: selected ? Theme.of(context).colorScheme.primary : null,
      ),
      onPressed: () => toggle(s),
    );
  }

  Widget manage() {
    final rows = pins;
    if (rows.isEmpty)
      return const Center(child: UiText('点节点、分类或标签旁的图钉，即可固定到首页'));
    return ReorderableListView.builder(
      buildDefaultDragHandles: false,
      itemCount: rows.length,
      onReorderItem: (from, to) {
        final items = rows.toList();
        final s = items.removeAt(from);
        items.insert(to, s);
        save(items);
      },
      itemBuilder: (context, i) {
        final s = rows[i];
        return ListTile(
          key: ValueKey('${s.kind}/${s.id}'),
          leading: ReorderableDragStartListener(
            index: i,
            child: const Padding(
              padding: EdgeInsets.symmetric(vertical: 8),
              child: Icon(Icons.drag_handle),
            ),
          ),
          title: Text(s.name),
          subtitle: s.parentName.isNotEmpty
              ? Text(s.parentName)
              : s.kind == 'node'
              ? Text(s.id)
              : null,
          trailing: pin(s),
          onTap: () => Navigator.pop(context, s),
        );
      },
    );
  }

  void change(String next) => setState(() {
    if (kind == 'pins' || next == 'pins') search = '';
    kind = next;
    if (kind != 'pins') future = widget.forum.sections(kind);
  });
  @override
  Widget build(BuildContext context) => SafeArea(
    child: Padding(
      padding: EdgeInsets.fromLTRB(
        16,
        8,
        16,
        MediaQuery.viewInsetsOf(context).bottom,
      ),
      child: Column(
        children: [
          Row(
            children: [
              Expanded(
                child: UiText(
                  widget.forum.discourse ? '分类与标签' : '频道与节点',
                  style: const TextStyle(
                    fontSize: 18,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              TextButton(
                onPressed: () =>
                    Navigator.pop(context, const ForumSection('', '全部', 'all')),
                child: const UiText('全部帖子'),
              ),
              IconButton(
                tooltip: uiTr(context, '关闭'),
                onPressed: () => Navigator.pop(context),
                icon: const Icon(Icons.close),
              ),
            ],
          ),
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              children: [
                Padding(
                  padding: const EdgeInsets.only(right: 8),
                  child: ChoiceChip(
                    label: const UiText('已固定'),
                    selected: kind == 'pins',
                    onSelected: (_) => change('pins'),
                  ),
                ),
                for (final entry
                    in (widget.forum.discourse
                            ? {'category': '分类', 'tag': '标签'}
                            : {
                                'tab': '首页频道',
                                'node': '全部节点',
                                'followed': '关注的节点',
                              })
                        .entries)
                  Padding(
                    padding: const EdgeInsets.only(right: 8),
                    child: ChoiceChip(
                      label: UiText(entry.value),
                      selected: kind == entry.key,
                      onSelected: (_) => change(entry.key),
                    ),
                  ),
              ],
            ),
          ),
          if (kind == 'pins') ...[
            if (pins.isNotEmpty)
              const UiText('拖动左侧手柄排序，点图钉移除', style: TextStyle(fontSize: 12)),
            Expanded(child: manage()),
          ] else ...[
            TextField(
              onChanged: (value) =>
                  setState(() => search = value.toLowerCase().trim()),
              decoration: InputDecoration(
                isDense: true,
                prefixIcon: const Icon(Icons.search),
                hintText: uiTr(
                  context,
                  kind == 'node' || kind == 'followed'
                      ? '搜索节点名称 / 英文名'
                      : (kind == 'tag' ? '搜索标签' : '搜索分类'),
                ),
              ),
            ),
            const SizedBox(height: 8),
            if (widget.forum.discourse && kind == 'category')
              const Align(
                alignment: Alignment.centerLeft,
                child: Padding(
                  padding: EdgeInsets.only(bottom: 6),
                  child: UiText('仅显示当前账号可见的分类', style: TextStyle(fontSize: 11)),
                ),
              ),
            Expanded(
              child: FutureBuilder<List<ForumSection>>(
                future: future,
                builder: (context, snapshot) {
                  if (snapshot.hasError)
                    return Center(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(snapshot.error.toString()),
                          TextButton(
                            onPressed: () => change(kind),
                            child: const UiText('重试'),
                          ),
                          if (ForumError.actionFor(snapshot.error) != null)
                            TextButton(
                              onPressed: () async {
                                if (!await authenticate(
                                      context,
                                      widget.forum,
                                    ) ||
                                    !mounted)
                                  return;
                                if (scope != readerScope(widget.forum)) {
                                  Navigator.pop(context);
                                } else {
                                  change(kind);
                                }
                              },
                              child: UiText(
                                ForumError.actionFor(snapshot.error)!,
                              ),
                            ),
                        ],
                      ),
                    );
                  if (!snapshot.hasData)
                    return const Center(child: CircularProgressIndicator());
                  final rows = snapshot.data!
                      .where(
                        (s) => '${s.parentName} ${s.name} ${s.id}'
                            .toLowerCase()
                            .contains(search),
                      )
                      .toList();
                  if (rows.isEmpty)
                    return Center(
                      child: UiText(
                        kind == 'followed' && search.isEmpty
                            ? '还没有关注的节点'
                            : '没有匹配的项目',
                      ),
                    );
                  return ListView.builder(
                    itemCount: rows.length,
                    itemBuilder: (context, i) {
                      final section = rows[i];
                      return ListTile(
                        dense: true,
                        visualDensity: const VisualDensity(vertical: -2),
                        contentPadding: EdgeInsets.zero,
                        leading: kind == 'category'
                            ? const Icon(Icons.folder_outlined, size: 18)
                            : null,
                        title: Text(
                          section.name,
                          style: TextStyle(
                            fontSize: 14,
                            fontWeight:
                                kind == 'category' && section.parentName.isEmpty
                                ? FontWeight.w700
                                : FontWeight.w500,
                          ),
                        ),
                        subtitle: kind == 'node'
                            ? Text(
                                section.id,
                                style: const TextStyle(fontSize: 11),
                              )
                            : section.parentName.isNotEmpty
                            ? Text(
                                '↳ ${section.parentName}',
                                style: const TextStyle(fontSize: 11),
                              )
                            : null,
                        trailing: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            if (section.count > 0)
                              Text(
                                '${section.count}',
                                style: const TextStyle(fontSize: 11),
                              ),
                            if (section.kind != 'tab' ||
                                !const {'all', 'hot'}.contains(section.id))
                              pin(section),
                          ],
                        ),
                        onTap: () => Navigator.pop(context, section),
                      );
                    },
                  );
                },
              ),
            ),
          ],
        ],
      ),
    ),
  );
}
