import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:prism_ui/prism_ui.dart';

import '../data/store.dart';

/// A line at the top of the window that leaves by itself.
void showMessage(
  String text, {
  BannerLevel level = BannerLevel.info,
  VoidCallback? onTap,
}) {
  final context = rootNavigatorKey.currentContext;
  if (context != null) {
    BannerHost.maybeOf(context)?.show(text, level: level, onTap: onTap);
  }
}

/// What stands in the way of writing the library, in a few words.
String whyNotWritten(LibraryStore store) => switch (store.trouble.value) {
  final error? => reasonOf(error, otherwise: '写入没有完成'),
  null => '写入没有完成',
};

Future<void> copyText(String text, {String message = '已复制'}) async {
  await Clipboard.setData(ClipboardData(text: text));
  showMessage(message, level: BannerLevel.success);
}

Future<bool> confirm(
  BuildContext context, {
  required String title,
  required String message,
  String action = '确定',
  bool destructive = false,
}) async {
  final answer = await showFloatingDialog<bool>(
    context: rootNavigatorKey.currentContext ?? context,
    child: Builder(
      builder: (context) => AlertDialog(
        title: title,
        destructive: destructive,
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('取消'),
          ),
          TextButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: Text(action),
          ),
        ],
        child: Text(message),
      ),
    ),
  );
  return answer ?? false;
}

/// Asks for a line of text. [value] stands selected, so that typing replaces
/// it, unless it is [kept] to be written on.
Future<String?> askText(
  BuildContext context, {
  required String title,
  required String label,
  String value = '',
  bool kept = false,
  String? Function(String? value)? validator,
}) => showFloatingDialog<String>(
  context: rootNavigatorKey.currentContext ?? context,
  child: InputDialog(
    title: title,
    value: value,
    labelText: label,
    autofocus: true,
    selectAll: !kept,
    validator:
        validator ??
        (value) => value == null || value.trim().isEmpty ? '不能为空' : null,
  ),
);
