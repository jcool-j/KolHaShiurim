import 'dart:io';

import 'package:path/path.dart' as p;

const databaseName = 'kol_hashiurim.sqlite';
const legacyDatabaseName = 'torah_shiurim.sqlite';

bool isWaitingRoomStagedName(String name) =>
    name == name.trim() && RegExp(r'^[0-9a-f]{32}\.[a-z0-9]+$').hasMatch(name);

/// Looks in the same known Documents folder used by older Windows releases.
/// Keep existing databases in place so SQLite retains any uncheckpointed WAL.
/// Store fresh databases outside Documents, under the same per-user root for
/// both executables. Never choose a location just because another is unreadable.
Future<File> resolveWindowsDatabaseFile({
  required Directory documents,
  required Directory localAppData,
}) async {
  final documentsEntries = await _entries(documents);
  final existingDocuments =
      await _existingDatabase(documentsEntries, databaseName) ??
      await _existingDatabase(documentsEntries, legacyDatabaseName);

  final appRoot = await _childDirectory(localAppData, 'KolHaShiurim');
  final dataRoot = appRoot == null
      ? null
      : await _childDirectory(appRoot, 'data');
  final existingLocal = dataRoot == null
      ? null
      : await _existingDatabase(await _entries(dataRoot), databaseName);

  if (existingDocuments != null && existingLocal != null) {
    throw FileSystemException(
      'KolHaShiurim databases exist in both Documents and LocalAppData; '
      'no database was opened. Back up both before choosing which to keep.',
      existingLocal.path,
    );
  }
  if (existingDocuments != null) return existingDocuments;
  if (existingLocal != null) return existingLocal;

  final directory = Directory(
    p.join(localAppData.path, 'KolHaShiurim', 'data'),
  );
  await directory.create(recursive: true);
  return File(p.join(directory.path, databaseName));
}

/// Directory listing errors propagate, unlike exists(), which can report false
/// for an inaccessible path. Match names as Windows does by default.
Future<Map<String, FileSystemEntity>> _entries(Directory directory) async => {
  await for (final entry in directory.list(followLinks: false))
    p.basename(entry.path).toLowerCase(): entry,
};

Future<Directory?> _childDirectory(Directory parent, String name) async {
  final entry = (await _entries(parent))[name.toLowerCase()];
  // A junction/symlink may point to the chosen data location. Follow it on the
  // subsequent listing, which fails if the target is unavailable or not a folder.
  return entry == null ? null : Directory(entry.path);
}

Future<File?> _existingDatabase(
  Map<String, FileSystemEntity> entries,
  String name,
) async {
  final database = entries[name];
  if (database != null) {
    if (await FileSystemEntity.type(database.path) !=
        FileSystemEntityType.file) {
      throw FileSystemException('Expected a database file', database.path);
    }
    return File(database.path);
  }
  for (final suffix in ['-wal', '-shm', '-journal']) {
    final sidecar = entries['$name$suffix'];
    if (sidecar != null) {
      throw FileSystemException(
        'Found a database sidecar without its matching database; '
        'no new database was created.',
        sidecar.path,
      );
    }
  }
  return null;
}
