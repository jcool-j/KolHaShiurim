import 'dart:convert';
import 'dart:io';

import 'package:kol_hashiurim/utils/managed_path_operations.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import 'database.dart';
import 'database_paths.dart';

class ManagerResetUnauthorized implements Exception {
  const ManagerResetUnauthorized();
}

/// The live data remains recoverable on failure. A complete backup might have
/// been written before the SQLite transaction failed or the session expired.
class ManagerResetFailed implements Exception {
  const ManagerResetFailed(this.cause, this.completeBackup);

  final Object cause;
  final Directory? completeBackup;

  @override
  String toString() => 'Manager reset failed: $cause';
}

class ManagerDataReset {
  ManagerDataReset({
    required this.database,
    required this.documents,
    required this.localAppData,
    required this.withoutUploader,
  });

  static Future<ManagerDataReset> forWindows(
    AppDatabase database,
    Future<Directory> Function(Future<Directory> Function()) withoutUploader,
  ) async {
    final local = Platform.environment['LOCALAPPDATA'];
    if (!Platform.isWindows || local == null || !p.isAbsolute(local)) {
      throw FileSystemException('Windows LocalAppData is unavailable.');
    }
    return ManagerDataReset(
      database: database,
      documents: await getApplicationDocumentsDirectory(),
      localAppData: Directory(local),
      withoutUploader: withoutUploader,
    );
  }

  final AppDatabase database;
  final Directory documents;
  final Directory localAppData;
  final Future<Directory> Function(Future<Directory> Function())
  withoutUploader;
  bool _running = false;

  /// No filesystem or database work takes place on cancellation. A second
  /// auth check after writing the backup prevents a logged-out session from
  /// committing the reset. A null verifier uses the Manager's normal rule:
  /// no application password is configured.
  Future<Directory?> run({
    required bool confirmed,
    required bool Function(String? verifier) mayReset,
  }) async {
    if (!confirmed) return null;
    if (_running) throw StateError('Manager reset is already running.');
    _running = true;
    try {
      return await withoutUploader(() => _run(mayReset));
    } finally {
      _running = false;
    }
  }

  Future<File> _resolveLiveDatabase() => resolveWindowsDatabaseFile(
    documents: documents,
    localAppData: localAppData,
    requireExisting: true,
  );

  Future<void> _checkActiveDatabase(String activePath, File expected) async {
    if (activePath.isEmpty ||
        !await FileSystemEntity.identical(activePath, expected.path)) {
      throw StateError('The active database location changed.');
    }
  }

  Future<Directory> _run(bool Function(String?) mayReset) async {
    Directory? completeBackup;
    try {
      // Validate the app-owned ancestors, filename and SQLite sidecars before
      // Drift can issue a query (or open its lazy connection) for this reset.
      final expected = await _resolveLiveDatabase();
      return await database.exclusively(() async {
        final db = database;
        final location = await db.customSelect('PRAGMA database_list').get();
        final dbPath = location
            .singleWhere((row) => row.read<String>('name') == 'main')
            .read<String>('file');
        await _checkActiveDatabase(dbPath, expected);
        final settings = await (db.select(
          db.appSettings,
        )..where((row) => row.id.equals(1))).getSingle();
        if (!mayReset(settings.adminPasswordVerifier)) {
          throw const ManagerResetUnauthorized();
        }
        // Do not rename or copy the live database files. SQLite builds a
        // standalone snapshot including committed WAL data; this works for
        // either legacy filename and keeps the resolver's choice unchanged.
        final protectedPaths = [
          for (final rabbi in await db.select(db.rabbis).get())
            rabbi.targetPath,
          for (final device in await db.select(db.devices).get())
            device.sourcePath,
        ];
        await _rejectOverlap(
          expected,
          protectedPaths,
          includeDescendants: false,
        );
        final backup = await _newBackupDirectory(protectedPaths);
        final snapshot = File(p.join(backup.path, 'database.sqlite'));
        await _checkActiveDatabase(dbPath, await _resolveLiveDatabase());
        await db.customStatement('VACUUM main INTO ?', [snapshot.path]);
        await _flush(snapshot);

        final requests = await db.select(db.waitingRoomRequests).get();
        final stageManifest = await _backUpStaging(
          backup,
          requests,
          protectedPaths,
        );
        final manifest = File(p.join(backup.path, 'manifest.tmp'));
        await manifest.writeAsString(
          const JsonEncoder.withIndent('  ').convert({
            'format': 1,
            'databaseFile': 'database.sqlite',
            'restoreDatabaseTo': dbPath,
            'staging': stageManifest,
          }),
          flush: true,
        );
        await manifest.rename(p.join(backup.path, 'COMPLETED.json'));
        completeBackup = backup;

        // Copying staged audio can take time. Recheck the live path and
        // sidecars before SQLite starts the write transaction.
        await _checkActiveDatabase(dbPath, await _resolveLiveDatabase());
        await db.transaction(() async {
          if (!mayReset(settings.adminPasswordVerifier)) {
            throw const ManagerResetUnauthorized();
          }
          // Reset only app tables and IDs. Don't delete, move, or dereference
          // any path stored in a row. In particular, original stage files are
          // deliberately left where they are as a second copy for recovery.
          await db.delete(db.waitingRoomRequests).go();
          await db.delete(db.waitingRoomSettings).go();
          await db.delete(db.transfers).go();
          await db.delete(db.userRabbiPermissions).go();
          await db.delete(db.devices).go();
          await db.delete(db.userCredentials).go();
          await db.delete(db.users).go();
          await db.delete(db.rabbis).go();
          await db.delete(db.appSettings).go();
          await db.customStatement(
            "DELETE FROM sqlite_sequence WHERE name IN "
            "('waiting_room_requests', 'transfers', 'devices', 'users', 'rabbis')",
          );
          await db.into(db.appSettings).insert(const AppSettingsCompanion());
          if (!mayReset(settings.adminPasswordVerifier)) {
            throw const ManagerResetUnauthorized();
          }
        });
        return backup;
      });
    } on ManagerResetUnauthorized {
      if (completeBackup == null) rethrow;
      throw ManagerResetFailed(
        const ManagerResetUnauthorized(),
        completeBackup,
      );
    } catch (error) {
      throw ManagerResetFailed(error, completeBackup);
    }
  }

  Future<Directory> _newBackupDirectory(List<String> protectedPaths) async {
    final root = await _literalChild(localAppData, 'KolHaShiurim');
    final backupRoot = await _literalChild(root, 'reset-backups');
    await _rejectOverlap(backupRoot, protectedPaths);
    await backupRoot.create(recursive: true);
    // createTemp picks a new directory and never overwrites an older backup.
    return backupRoot.createTemp('reset-');
  }

  Future<List<Map<String, String>>> _backUpStaging(
    Directory backup,
    List<WaitingRoomRequest> requests,
    List<String> protectedPaths,
  ) async {
    final manifest = <Map<String, String>>[];
    if (requests.isEmpty) return manifest;
    final roots = {
      'local': await _literalChild(
        await _literalChild(localAppData, 'KolHaShiurim'),
        'waiting-room',
      ),
      'documents': await _literalChild(
        await _literalChild(documents, 'KolHaShiurim'),
        'waiting-room',
      ),
    };
    for (final request in requests) {
      final name = request.stagedName;
      if (!isWaitingRoomStagedName(name)) {
        throw StateError(
          'Invalid staging reference for request ${request.id}.',
        );
      }
      var found = false;
      for (final entry in roots.entries) {
        final staged = File(p.join(entry.value.path, name));
        final type = await FileSystemEntity.type(
          staged.path,
          followLinks: false,
        );
        if (type == FileSystemEntityType.notFound) continue;
        if (type != FileSystemEntityType.file ||
            !isOrdinaryManagedEntry(staged.path)) {
          throw FileSystemException(
            'Expected a regular staging file',
            staged.path,
          );
        }
        await _rejectOverlap(entry.value, protectedPaths);
        final relative = p.join('waiting-room-${entry.key}', name);
        final copy = File(p.join(backup.path, relative));
        await copy.parent.create();
        await staged.copy(copy.path);
        await _flush(copy);
        if (await copy.length() == 0 ||
            await copy.length() != await staged.length()) {
          throw FileSystemException('Incomplete staging copy', copy.path);
        }
        manifest.add({'file': relative, 'restoreTo': staged.path});
        found = true;
      }
      if (!found &&
          (request.status == WaitingRoomStatus.pending ||
              request.status == WaitingRoomStatus.publishing)) {
        throw StateError(
          'The staged file for request ${request.id} is missing.',
        );
      }
    }
    return manifest;
  }

  /// The base may be Windows' configured Documents or LocalAppData path, but
  /// an app-owned child is never allowed to redirect writes/reads elsewhere.
  static Future<Directory> _literalChild(Directory parent, String name) async {
    final path = p.join(parent.path, name);
    final type = await FileSystemEntity.type(path, followLinks: false);
    if (type == FileSystemEntityType.notFound) return Directory(path);
    if (type != FileSystemEntityType.directory ||
        !isOrdinaryManagedEntry(path)) {
      throw FileSystemException('Expected an app-owned directory', path);
    }
    final expected = p.join(await parent.resolveSymbolicLinks(), name);
    if (!p.equals(expected, await Directory(path).resolveSymbolicLinks())) {
      throw FileSystemException(
        'App-owned directory redirects elsewhere',
        path,
      );
    }
    return Directory(path);
  }

  static Future<void> _rejectOverlap(
    FileSystemEntity appEntry,
    Iterable<String> protectedPaths, {
    bool includeDescendants = true,
  }) async {
    final canonicalEntry = await appEntry.exists()
        ? await appEntry.resolveSymbolicLinks()
        : p.join(
            await _realPathForNewDirectory(appEntry.parent),
            p.basename(appEntry.path),
          );
    for (final path in protectedPaths.where(p.isAbsolute)) {
      final protected = await _realPathForNewDirectory(Directory(path));
      if (p.equals(protected, canonicalEntry) ||
          p.isWithin(protected, canonicalEntry) ||
          (includeDescendants && p.isWithin(canonicalEntry, protected))) {
        throw FileSystemException(
          'App data overlaps a lesson/source folder',
          path,
        );
      }
    }
  }

  static Future<String> _realPathForNewDirectory(Directory directory) async {
    final path = p.normalize(directory.absolute.path);
    final normalized = Directory(path);
    if (await normalized.exists()) return normalized.resolveSymbolicLinks();
    final parent = normalized.parent;
    if (p.equals(parent.path, path)) return path;
    return p.join(await _realPathForNewDirectory(parent), p.basename(path));
  }

  static Future<void> _flush(File file) async {
    final handle = await file.open(mode: FileMode.append);
    try {
      await handle.flush();
    } finally {
      await handle.close();
    }
  }
}
