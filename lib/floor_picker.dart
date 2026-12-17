import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'ui_text.dart';

class FloorPicker extends StatefulWidget {
  final int current, last;
  const FloorPicker({super.key, required this.current, required this.last});
  @override
  State<FloorPicker> createState() => _FloorPickerState();
}

class _FloorPickerState extends State<FloorPicker> {
  late final input = TextEditingController(
    text: widget.current > 0 ? '${widget.current}' : '',
  );
  late int number = widget.current.clamp(1, widget.last);
  @override
  void dispose() {
    input.dispose();
    super.dispose();
  }

  void go(int value) => Navigator.pop(context, value);
  @override
  Widget build(BuildContext context) {
    final target = int.tryParse(input.text) ?? 0;
    return SafeArea(
      child: SingleChildScrollView(
        padding: EdgeInsets.fromLTRB(
          20,
          0,
          20,
          MediaQuery.viewInsetsOf(context).bottom + 16,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              children: [
                Expanded(
                  child: UiText(
                    '楼层导航',
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                ),
                Text(
                  '#$number / ${widget.last}',
                  style: Theme.of(context).textTheme.labelLarge,
                ),
              ],
            ),
            if (widget.last > 1)
              Slider(
                min: 1,
                max: widget.last.toDouble(),
                value: number.toDouble(),
                onChanged: (n) => setState(() {
                  number = n.round();
                  input.text = '$number';
                }),
              ),
            Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: input,
                    keyboardType: TextInputType.number,
                    textInputAction: TextInputAction.go,
                    inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                    onTap: () => input.selection = TextSelection(
                      baseOffset: 0,
                      extentOffset: input.text.length,
                    ),
                    onChanged: (value) => setState(() {
                      number = (int.tryParse(value) ?? 1).clamp(1, widget.last);
                    }),
                    onSubmitted: (_) {
                      if (target > 0) go(target);
                    },
                    decoration: InputDecoration(
                      prefixText: '# ',
                      hintText: uiTr(context, '输入楼层'),
                      isDense: true,
                      border: const OutlineInputBorder(),
                    ),
                  ),
                ),
                const SizedBox(width: 12),
                FilledButton(
                  onPressed: target > 0 ? () => go(target) : null,
                  child: const UiText('跳转'),
                ),
              ],
            ),
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                TextButton(onPressed: () => go(0), child: const UiText('回到正文')),
                TextButton(
                  onPressed: () => go(-1),
                  child: const UiText('最后一条回复'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
