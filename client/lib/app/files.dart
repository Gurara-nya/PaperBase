import 'dart:convert';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:prism_ui/prism_ui.dart' show BannerLevel;

import '../data/importer.dart';
import 'messages.dart';

// Left to itself the dialog is a window of its own, which gets lost behind the
// app's and can be opened twice.
const _windows = WindowsOptions(lockParentWindow: true);

/// Null where the choice was cancelled or is no plain folder.
Future<String?> pickFolder(String title) async {
  final folder = await FilePicker.pickDirectory(
    dialogTitle: title,
    windowsOptions: _windows,
  );
  if (folder == null) {
    return null;
  }
  if (folder.isScheme('file')) {
    return folder.toFilePath();
  }
  if (folder.scheme.isEmpty && folder.path.isNotEmpty) {
    return Uri.decodeComponent(folder.path);
  }
  if (Platform.isAndroid &&
      folder.isScheme('content') &&
      folder.authority == 'com.android.externalstorage.documents') {
    final decoded = Uri.decodeComponent(folder.path);
    final treeIdx = decoded.indexOf('/tree/');
    if (treeIdx >= 0) {
      final spec = decoded.substring(treeIdx + '/tree/'.length);
      final colon = spec.indexOf(':');
      if (colon > 0) {
        final vol = spec.substring(0, colon);
        final rel = spec.substring(colon + 1);
        final base = vol == 'primary' ? '/storage/emulated/0' : '/storage/$vol';
        return rel.isEmpty ? base : p.join(base, rel);
      }
    }
  }
  return null;
}

/// Files that end in one of [extensions]; empty where the choice was cancelled.
Future<List<String>> pickFiles(String title, List<String> extensions) async {
  final files = await FilePicker.pickFiles(
    dialogTitle: title,
    type: FileType.custom,
    allowedExtensions: extensions,
    windowsOptions: _windows,
  );
  return [for (final file in files) ?file.path];
}

Future<String?> pickFile(String title, String extension) async {
  final file = await FilePicker.pickFile(
    dialogTitle: title,
    type: FileType.custom,
    allowedExtensions: [extension],
    windowsOptions: _windows,
  );
  return file?.path;
}

/// For picked files that have been dealt with: what a phone hands over are
/// copies made for the app, which would stay.
Future<void> dropCopies(List<String> picked) async {
  if (readsFolders || picked.isEmpty) {
    return;
  }
  try {
    // One and the same folder goes by several names there.
    final temporary = await getTemporaryDirectory();
    final real = await temporary.resolveSymbolicLinks();
    for (final path in picked) {
      final file = File(await File(path).resolveSymbolicLinks());
      if (p.isWithin(real, file.path)) {
        await file.delete();
      }
    }
  } on FileSystemException {
    // The system clears that folder when it needs the room.
  }
}

/// Asks where [text] should go, writes it there and says so with [done].
Future<void> saveText(
  String text, {
  required String name,
  required String mimeType,
  required String title,
  required String done,
}) async {
  try {
    final place = await FilePicker.saveFile(
      dialogTitle: title,
      fileName: name,
      mimeType: mimeType,
      bytes: utf8.encode(text),
      windowsOptions: _windows,
    );
    if (place != null) {
      showMessage(done, level: BannerLevel.success);
    }
  } on FileSystemException {
    showMessage('没能存到那里，换个位置再试', level: BannerLevel.error);
  }
}
