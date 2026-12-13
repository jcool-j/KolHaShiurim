import 'dart:io';
import 'dart:math';

import 'package:drift/drift.dart';
import 'package:kol_hashiurim/core/database/database.dart';
import 'package:kol_hashiurim/core/database/database_paths.dart';
import 'package:kol_hashiurim/services/file_service.dart';
import 'package:kol_hashiurim/services/password_verifier.dart';
import 'package:kol_hashiurim/utils/file_name_sanitizer.dart';
import 'package:kol_hashiurim/utils/move_file_without_replacing.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

class WaitingRoomReviewerAccess {
  const WaitingRoomReviewerAccess._(this._verifier);
  final String _verifier;
}

class WaitingRoomRepository {
  WaitingRoomRepository(this._database, {Directory? stagingDirectory})
    : _stagingDirectory = stagingDirectory;

  final AppDatabase _database;
  final Directory? _stagingDirectory;
  static const _settingsId = 1;
  static const _audioExtensions = {
    '.mp3',
    '.wav',
    '.m4a',
    '.aac',
    '.ogg',
    '.flac',
    '.wma',
    '.aiff',
    '.alac',
    '.amr',
    '.opus',
    '.dsd',
    '.pcm',
  };

  Future<WaitingRoomSetting> getSettings() async =>
      await (_database.select(
        _database.waitingRoomSettings,
      )..where((row) => row.id.equals(_settingsId))).getSingleOrNull() ??
      const WaitingRoomSetting(id: _settingsId, enabled: false);

  Future<void> saveSettings({
    required bool enabled,
    String? reviewerPassword,
    bool clearReviewerPassword = false,
  }) async {
    String? verifier;
    if (reviewerPassword != null) {
      if (reviewerPassword.runes.length < 4 ||
          reviewerPassword.length > 1024) {
        throw ArgumentError(
          'Reviewer password must have at least 4 characters.',
        );
      }
      verifier = await createPasswordVerifier(reviewerPassword);
    }
    await _database.transaction(() async {
      final current = await getSettings();
      await _database
          .into(_database.waitingRoomSettings)
          .insertOnConflictUpdate(
            WaitingRoomSettingsCompanion(
              id: const Value(_settingsId),
              enabled: Value(enabled),
              reviewerPasswordVerifier: Value(
                clearReviewerPassword
                    ? null
                    : verifier ?? current.reviewerPasswordVerifier,
              ),
            ),
          );
    });
  }

  Future<WaitingRoomReviewerAccess?> signInReviewer(String password) async {
    if (password.isEmpty || password.length > 1024) return null;
    final verifier = (await getSettings()).reviewerPasswordVerifier;
    if (!await matchesPasswordVerifier(password, verifier) ||
        verifier == null ||
        verifier != (await getSettings()).reviewerPasswordVerifier) {
      return null;
    }
    return WaitingRoomReviewerAccess._(verifier);
  }

  Future<bool> reviewerAccessIsCurrent(
    WaitingRoomReviewerAccess access,
  ) async => access._verifier == (await getSettings()).reviewerPasswordVerifier;

  Future<void> _checkReviewer(WaitingRoomReviewerAccess? access) async {
    if (access != null && !await reviewerAccessIsCurrent(access)) {
      throw StateError('Reviewer access has expired.');
    }
  }

  /// Receives the selected or trimmed audio and creates a private staged copy.
  Future<int> createWaitingRoomRequest({
    required File source,
    required int rabbiId,
    String? relativeTarget,
    required String fileName,
    String? senderNote,
  }) async {
    if (!(await getSettings()).enabled) {
      throw StateError('Waiting room is off.');
    }
    final relative = _relativeFolder(relativeTarget);
    final safeName = sanitizeFileName(fileName, fallback: '');
    final extension = p.extension(safeName).toLowerCase();
    final allowDocuments = (await _database.getAppSettings()).allowDocuments;
    if (safeName.length > 200 ||
        !(_audioExtensions.contains(extension) ||
            (allowDocuments && documentExtensions.contains(extension))) ||
        p.extension(source.path).toLowerCase() != extension ||
        RegExp(
          r'^(CON|PRN|AUX|NUL|COM[1-9]|LPT[1-9])(?:\.|$)',
          caseSensitive: false,
        ).hasMatch(safeName)) {
      throw ArgumentError('Choose an audio file with a valid name.');
    }
    final note = senderNote?.trim();
    if (note != null && note.length > 2000) {
      throw ArgumentError('Note is too long.');
    }
    if (await FileSystemEntity.type(source.path, followLinks: false) !=
            FileSystemEntityType.file ||
        await source.length() == 0) {
      throw ArgumentError('Select a readable, non-empty audio file.');
    }

    final folder = await _targetFolder(rabbiId, relative);
    final staging = await _stageRoot();
    await _checkPrivateStaging(staging, folder.path);
    final random = Random.secure();
    final token = List.generate(
      16,
      (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0'),
    ).join();
    final stagedName = '$token$extension';
    final staged = File(p.join(staging.path, stagedName));
    try {
      await source.copy(staged.path);
      return await _database.transaction(() async {
        if (!(await getSettings()).enabled) {
          throw StateError('Waiting room is off.');
        }
        return _database
            .into(_database.waitingRoomRequests)
            .insert(
              WaitingRoomRequestsCompanion.insert(
                rabbiId: rabbiId,
                relativeTarget: Value(relative),
                fileName: safeName,
                stagedName: stagedName,
                senderNote: Value(note == '' ? null : note),
                createdAt: DateTime.now().toUtc(),
              ),
            );
      });
    } catch (_) {
      await _deleteIfPresent(staged);
      rethrow;
    }
  }

  Future<List<WaitingRoomRequest>> listRequests({
    WaitingRoomReviewerAccess? reviewer,
  }) async {
    await _checkReviewer(reviewer);
    final requests = _database.waitingRoomRequests;
    final query = _database.select(requests)
      ..where(
        (row) =>
            row.status.equalsValue(WaitingRoomStatus.pending) |
            row.status.equalsValue(WaitingRoomStatus.publishing),
      )
      ..orderBy([(row) => OrderingTerm.asc(row.id)]);
    return query.get();
  }

  /// Call on opening the reviewer. A player or removable drive can keep a file
  /// busy briefly after a decision on Windows.
  Future<void> cleanupDecidedStaging({
    WaitingRoomReviewerAccess? reviewer,
  }) async {
    await _checkReviewer(reviewer);
    final rows =
        await (_database.select(_database.waitingRoomRequests)..where(
              (row) =>
                  row.status.equalsValue(WaitingRoomStatus.approved) |
                  row.status.equalsValue(WaitingRoomStatus.rejected),
            ))
            .get();
    for (final row in rows) {
      await _deleteIfPresent(await _stagedFile(row));
    }
  }

  Future<File> openPreview(
    int id, {
    WaitingRoomReviewerAccess? reviewer,
  }) async {
    await _checkReviewer(reviewer);
    final row = await _request(id);
    if (row.decidedAt != null) {
      throw StateError('This request has been decided.');
    }
    final file = await _stagedFile(row);
    if (await FileSystemEntity.type(file.path, followLinks: false) !=
        FileSystemEntityType.file) {
      throw StateError('The staged recording is unavailable.');
    }
    return file;
  }

  Future<String> approve(int id, {WaitingRoomReviewerAccess? reviewer}) async {
    // Reserve the final name in SQLite before publishing. A restart can finish
    // the same approval without publishing a duplicate or replacing a lesson.
    await _database.transaction(() async {
      await _lockRequest(id);
      await _checkReviewer(reviewer);
      final row = await _request(id);
      if (row.status == WaitingRoomStatus.approved ||
          row.status == WaitingRoomStatus.publishing) {
        return;
      }
      if (row.status != WaitingRoomStatus.pending) {
        throw StateError('This request has been decided.');
      }
      final folder = await _targetFolder(row.rabbiId, row.relativeTarget);
      final staging = await _stageRoot();
      await _checkPrivateStaging(staging, folder.path);
      final path = await _availablePath(folder, row.fileName);
      await _writeRequest(
        id,
        WaitingRoomRequestsCompanion(
          status: const Value(WaitingRoomStatus.publishing),
          publishedPath: Value(path),
        ),
      );
    });

    try {
      final row = await _database.transaction(() async {
        await _lockRequest(id);
        await _checkReviewer(reviewer);
        final row = await _request(id);
        if (row.status == WaitingRoomStatus.approved) return row;
        if (row.status != WaitingRoomStatus.publishing ||
            row.publishedPath == null) {
          throw StateError('Approval was cancelled.');
        }
        final destination = File(row.publishedPath!);
        final staged = await _stagedFile(row);
        if (await FileSystemEntity.type(staged.path, followLinks: false) !=
            FileSystemEntityType.file) {
          throw StateError('The staged recording is unavailable.');
        }
        final targetType = await FileSystemEntity.type(
          destination.path,
          followLinks: false,
        );
        if (targetType == FileSystemEntityType.notFound) {
          final folder = await _targetFolder(row.rabbiId, row.relativeTarget);
          if (!p.equals(folder.path, destination.parent.path)) {
            throw StateError('Destination changed since approval began.');
          }
          await _checkPrivateStaging(await _stageRoot(), folder.path);
          await _publishRecording(row, staged, destination);
        } else if (targetType != FileSystemEntityType.file ||
            !await _sameRecording(staged, destination)) {
          throw _DestinationOccupied(destination.path);
        }
        await _writeRequest(
          id,
          WaitingRoomRequestsCompanion(
            status: const Value(WaitingRoomStatus.approved),
            decidedAt: Value(DateTime.now().toUtc()),
          ),
        );
        return row;
      });
      await _deleteIfPresent(await _stagedFile(row));
      return row.publishedPath!;
    } on _DestinationOccupied catch (collision) {
      await (_database.update(_database.waitingRoomRequests)..where(
            (row) =>
                row.id.equals(id) &
                row.status.equalsValue(WaitingRoomStatus.publishing) &
                row.publishedPath.equals(collision.path),
          ))
          .write(
            const WaitingRoomRequestsCompanion(
              status: Value(WaitingRoomStatus.pending),
              publishedPath: Value(null),
            ),
          );
      throw StateError(
        'A different recording occupies this name. Retry to select a free name.',
      );
    }
  }

  Future<void> reject(int id, {WaitingRoomReviewerAccess? reviewer}) async {
    final row = await _database.transaction(() async {
      await _lockRequest(id);
      await _checkReviewer(reviewer);
      final row = await _request(id);
      if (row.status == WaitingRoomStatus.rejected) return row;
      final path = row.publishedPath;
      if (row.status == WaitingRoomStatus.approved ||
          (path != null &&
              await FileSystemEntity.type(path, followLinks: false) !=
                  FileSystemEntityType.notFound)) {
        throw StateError(
          'The request has already been published or needs approval resumed.',
        );
      }
      await _writeRequest(
        id,
        WaitingRoomRequestsCompanion(
          status: const Value(WaitingRoomStatus.rejected),
          decidedAt: Value(DateTime.now().toUtc()),
          publishedPath: const Value(null),
        ),
      );
      return row;
    });
    await _deleteIfPresent(await _stagedFile(row));
  }

  Future<WaitingRoomRequest> _request(int id) => (_database.select(
    _database.waitingRoomRequests,
  )..where((row) => row.id.equals(id))).getSingle();

  Future<void> _lockRequest(int id) async {
    // Acquire SQLite's write lock before reading from another GUI process.
    await _database.customUpdate(
      'UPDATE waiting_room_requests SET status = status WHERE id = ?',
      variables: [Variable.withInt(id)],
    );
  }

  Future<void> _writeRequest(
    int id,
    WaitingRoomRequestsCompanion values,
  ) async {
    await (_database.update(
      _database.waitingRoomRequests,
    )..where((row) => row.id.equals(id))).write(values);
  }

  Future<Directory> _stageRoot() async {
    final root = _stagingDirectory ?? await _defaultStageRoot();
    await root.create(recursive: true);
    if (await FileSystemEntity.type(root.path, followLinks: false) !=
        FileSystemEntityType.directory) {
      throw StateError('The staging folder is invalid.');
    }
    return Directory(await root.resolveSymbolicLinks());
  }

  Future<Directory> _defaultStageRoot() async {
    final local = Platform.isWindows
        ? Platform.environment['LOCALAPPDATA']
        : null;
    final parent = local != null && p.isAbsolute(local)
        ? Directory(local)
        : await getApplicationDocumentsDirectory();
    return Directory(p.join(parent.path, 'KolHaShiurim', 'waiting-room'));
  }

  Future<File> _stagedFile(WaitingRoomRequest row) async {
    if (!isWaitingRoomStagedName(row.stagedName)) {
      throw StateError('Invalid staging reference.');
    }
    final root = await _stageRoot();
    return File(p.join(root.path, row.stagedName));
  }

  static String? _relativeFolder(String? path) {
    if (path == null || path.isEmpty) return null;
    final normalized = path.replaceAll('\\', '/');
    if (RegExp(r'[:\x00-\x1f]').hasMatch(normalized) ||
        normalized
            .split('/')
            .any((part) => part.isEmpty || part == '.' || part == '..')) {
      throw ArgumentError('Choose a folder below the selected rabbi.');
    }
    return normalized;
  }

  Future<Directory> _targetFolder(int rabbiId, String? relativeTarget) async {
    final rabbi = await (_database.select(
      _database.rabbis,
    )..where((row) => row.id.equals(rabbiId))).getSingleOrNull();
    if (rabbi == null || !p.isAbsolute(rabbi.targetPath)) {
      throw StateError('The target folder is unavailable.');
    }
    final rootDirectory = Directory(rabbi.targetPath);
    if (!await rootDirectory.exists()) {
      throw StateError('The target folder is unavailable.');
    }
    final root = await rootDirectory.resolveSymbolicLinks();
    final relative = _relativeFolder(relativeTarget);
    if (relative == null) return Directory(root);
    final directory = Directory(p.joinAll([root, ...relative.split('/')]));
    if (!await directory.exists()) {
      throw StateError('The target folder is unavailable.');
    }
    final folder = await directory.resolveSymbolicLinks();
    if (!p.isWithin(root, folder)) {
      throw ArgumentError('Destination is outside the rabbi folder.');
    }
    return Directory(folder);
  }

  Future<void> _checkPrivateStaging(Directory staging, String target) async {
    final publicFolders = await _database.select(_database.rabbis).get();
    for (final path in [
      target,
      ...publicFolders.map((row) => row.targetPath),
    ]) {
      final directory = Directory(path);
      if (!p.isAbsolute(path) || !await directory.exists()) continue;
      final publicPath = await directory.resolveSymbolicLinks();
      if (p.equals(publicPath, staging.path) ||
          p.isWithin(publicPath, staging.path) ||
          p.isWithin(staging.path, publicPath)) {
        throw StateError(
          'The private waiting room overlaps a public destination.',
        );
      }
    }
  }

  Future<String> _availablePath(Directory target, String name) async {
    final reserved =
        (await _database.select(_database.waitingRoomRequests).get())
            .map((row) => row.publishedPath)
            .nonNulls
            .toList();
    final stem = p.basenameWithoutExtension(name);
    final ext = p.extension(name);
    for (var suffix = 1; ; suffix++) {
      final path = p.join(
        target.path,
        suffix == 1 ? name : '$stem ($suffix)$ext',
      );
      if (!reserved.any((other) => p.equals(path, other)) &&
          await FileSystemEntity.type(path, followLinks: false) ==
              FileSystemEntityType.notFound) {
        return path;
      }
    }
  }

  static Future<void> _publishRecording(
    WaitingRoomRequest row,
    File staged,
    File destination,
  ) async {
    final temp = File(
      p.join(destination.parent.path, '.kol-waiting-${row.stagedName}.part'),
    );
    try {
      // The temporary non-audio file is visible only during an explicit approval.
      await _deleteIfPresent(temp);
      await staged.copy(temp.path);
      final handle = await temp.open(mode: FileMode.append);
      try {
        await handle.flush();
      } finally {
        await handle.close();
      }
      if (!await moveFileWithoutReplacing(temp, destination)) {
        throw _DestinationOccupied(destination.path);
      }
    } finally {
      await _deleteIfPresent(temp);
    }
  }

  static Future<bool> _sameRecording(File left, File right) async {
    if (await left.length() != await right.length()) return false;
    final a = await left.open();
    try {
      final b = await right.open();
      try {
        while (true) {
          final bytes = await a.read(64 * 1024);
          final other = await b.read(bytes.length);
          if (bytes.length != other.length) return false;
          if (bytes.isEmpty) return (await b.read(1)).isEmpty;
          for (var i = 0; i < bytes.length; i++) {
            if (bytes[i] != other[i]) return false;
          }
        }
      } finally {
        await b.close();
      }
    } finally {
      await a.close();
    }
  }

  static Future<void> _deleteIfPresent(File file) async {
    try {
      if (await file.exists()) await file.delete();
    } on FileSystemException {
      // Keep the decision durable if a player still holds the staged copy.
    }
  }
}

class _DestinationOccupied implements Exception {
  const _DestinationOccupied(this.path);
  final String path;
}
