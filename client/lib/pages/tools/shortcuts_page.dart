import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';

import '../../ui/ui.dart';

/// The keys that work, by where they do.
class ShortcutsPage extends StatelessWidget {
  const ShortcutsPage({super.key});

  static List<(String, List<(String, List<String>)>)> get _groups {
    final mac = defaultTargetPlatform == TargetPlatform.macOS;
    final main = mac ? '⌘' : 'Ctrl';
    return [
      (
        '到处都行',
        [
          ('换到概览、文库、知识、审阅、工具', ['$main 1', '…', '$main 5']),
          ('搜索当前页面', ['$main F']),
          ('返回上一页', [mac ? '⌘ [' : 'Alt ←']),
          ('退出搜索、菜单、弹窗或详情页', ['Esc']),
        ],
      ),
      (
        '文库',
        [
          ('移动到上下左右的论文', ['↑', '↓', '←', '→']),
          ('打开阅读', ['Enter']),
          ('全选', ['$main A']),
          ('移出文库', [mac ? '⌘ ⌫' : 'Delete']),
          ('取消选择或收起详情', ['Esc']),
        ],
      ),
      (
        '阅读器',
        [
          ('翻一屏', ['Space', 'Shift Space']),
          ('翻一页', ['←', '→']),
          ('到开头、到末尾', mac ? ['⌘ ↑', '⌘ ↓'] : ['Home', 'End']),
          ('展开或收起侧栏', ['$main B']),
          ('放大、缩小、适合宽度', ['$main +', '$main −', '$main 0']),
          ('下一处、上一处搜索结果', ['Enter', 'Shift Enter']),
        ],
      ),
      (
        '审阅',
        [
          ('上一条、下一条意见', ['↑', '↓']),
          ('采纳', ['A']),
          ('忽略', ['X']),
          ('收起详情', ['Esc']),
        ],
      ),
    ];
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    title: '快捷键',
    body: SectionsView(
      bottom: 24,
      children: [
        for (final (title, rows) in _groups)
          generateSection(
            title: title,
            items: [
              for (final (label, keys) in rows)
                ListItem(
                  title: Text(label),
                  trailing: Row(
                    mainAxisSize: MainAxisSize.min,
                    spacing: 5,
                    children: [for (final key in keys) _Key(key)],
                  ),
                ),
            ],
          ),
      ],
    ),
  );
}

class _Key extends StatelessWidget {
  const _Key(this.label);

  final String label;

  @override
  Widget build(BuildContext context) {
    final style = AppTextStyle.caption1
        .of(context, emphasized: true)
        .copyWith(color: context.colorScheme.onSurfaceVariant);
    if (label == '…') {
      return Text(label, style: style);
    }
    return DecoratedBox(
      decoration: ShapeDecoration(
        color: SurfaceLevel.inset.colorOf(context.colorScheme),
        shape: AppShape.all(8),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
        child: Text(label, style: style),
      ),
    );
  }
}
