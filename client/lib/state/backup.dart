import 'dart:convert';

import '../data/settings.dart';
import '../model/json.dart';
import 'library.dart';

const _kind = 'paperbase-backup';

/// Everything but the PDFs: records, collections, notes, highlights, reviews
/// and settings. The window's place belongs to this computer and stays out.
String backupOf(Library library, AppSettings settings) =>
    const JsonEncoder.withIndent(' ').convert({
      'kind': _kind,
      'version': 1,
      'createdAt': DateTime.now().toIso8601String(),
      'library': library.toJson(),
      'settings': settings.toJson()
        ..remove('window')
        ..remove('watchedFolders')
        ..remove('luminaPath')
        ..remove('nasToken'),
    });

class Backup {
  const Backup({required this.library, this.settings, this.createdAt});

  final Library library;
  final Json? settings;
  final DateTime? createdAt;
}

/// Null when [text] is no backup.
Backup? readBackup(String text) {
  try {
    final json = jsonDecode(text);
    if (json is! Map || json['kind'] != _kind) {
      return null;
    }
    final own = json.cast<String, dynamic>();
    final library = own.object('library');
    return library == null
        ? null
        : Backup(
            library: Library.fromJson(library),
            settings: own.object('settings'),
            createdAt: own.time('createdAt'),
          );
  } on FormatException {
    return null;
  }
}
