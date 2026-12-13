import 'dart:io';

import 'package:kol_hashiurim/utils/managed_path_operations.dart';
import 'package:path/path.dart' as p;

const databaseName = 'kol_hashiurim.sqlite';
const _sqliteSidecarSuffixes = ['-wal', '-shm', '-journal'];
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
  bool requireExisting = false,
}) async {
  // Documents is supplied by the OS and can legitimately be redirected.
  // Don't apply the app-owned path rules to the configured folder itself.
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
  if (requireExisting) {
    throw FileSystemException('The existing KolHaShiurim database is missing.');
  }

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
  if (entry == null) return null;
  await _requireOrdinaryEntry(entry.path, FileSystemEntityType.directory);
  return Directory(entry.path);
}

Future<void> _requireOrdinaryEntry(
  String path,
  FileSystemEntityType expected,
) async {
  if (await FileSystemEntity.type(path, followLinks: false) != expected ||
      !isOrdinaryManagedEntry(path)) {
    throw FileSystemException('Expected an ordinary SQLite data entry', path);
  }
}

Future<File?> _existingDatabase(
  Map<String, FileSystemEntity> entries,
  String name,
) async {
  final database = entries[name];
  if (database != null) {
    await _requireOrdinaryEntry(database.path, FileSystemEntityType.file);
  }
  for (final suffix in _sqliteSidecarSuffixes) {
    final sidecar = entries['$name$suffix'];
    if (sidecar == null) continue;
    if (database == null) {
      throw FileSystemException(
        'Found a database sidecar without its matching database; '
        'no new database was created.',
        sidecar.path,
      );
    }
    await _requireOrdinaryEntry(sidecar.path, FileSystemEntityType.file);
  }
  return database == null ? null : File(database.path);
}
