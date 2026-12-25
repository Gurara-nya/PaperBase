import 'dart:async';

import 'package:desktop_drop/desktop_drop.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../ui/ui.dart';
import 'import_flow.dart';
import 'window.dart';

/// Takes PDFs dropped anywhere on the window.
class DropImport extends ConsumerStatefulWidget {
  const DropImport({super.key, required this.child});

  final Widget child;

  @override
  ConsumerState<DropImport> createState() => _DropImportState();
}

class _DropImportState extends ConsumerState<DropImport> {
  var _over = false;

  @override
  Widget build(BuildContext context) {
    if (!isDesktop) {
      return widget.child;
    }
    return DropTarget(
      onDragEntered: (_) => setState(() => _over = true),
      onDragExited: (_) => setState(() => _over = false),
      onDragDone: (details) {
        setState(() => _over = false);
        unawaited(
          importPaths(ref, [for (final file in details.files) file.path]),
        );
      },
      child: Stack(
        fit: StackFit.expand,
        children: [
          widget.child,
          IgnorePointer(
            child: SpringBuilder(
              value: _over ? 1 : 0,
              spring: Springs.lively,
              builder: (context, value, child) {
                if (value <= 0.001) {
                  return const SizedBox.shrink();
                }
                final shown = value.clamp(0.0, 1.0);
                return Opacity(
                  opacity: shown,
                  child: ColoredBox(
                    color: SurfaceLevel.page
                        .colorOf(context.colorScheme)
                        .withValues(alpha: 0.82),
                    child: Center(
                      child: Transform.scale(
                        scale: 0.86 + 0.14 * value,
                        child: child,
                      ),
                    ),
                  ),
                );
              },
              child: const _DropHint(),
            ),
          ),
        ],
      ),
    );
  }
}

class _DropHint extends StatelessWidget {
  const _DropHint();

  @override
  Widget build(BuildContext context) {
    final colorScheme = context.colorScheme;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 44, vertical: 34),
      decoration: ShapeDecoration(
        color: colorScheme.primary,
        shape: AppShape.all(34),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        spacing: 12,
        children: [
          GlyphIcon(
            AppGlyphs.importFile,
            size: 40,
            color: colorScheme.onPrimary,
          ),
          Text(
            '松开即导入',
            style: AppTextStyle.title3
                .of(context, emphasized: true)
                .copyWith(color: colorScheme.onPrimary),
          ),
          Text(
            'PDF、BibTeX，或装着它们的文件夹',
            style: AppTextStyle.footnote
                .of(context)
                .copyWith(color: colorScheme.onPrimary.opacity80),
          ),
        ],
      ),
    );
  }
}
