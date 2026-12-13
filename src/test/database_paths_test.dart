import 'dart:io';

import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kol_hashiurim/core/database/database.dart';
import 'package:kol_hashiurim/core/database/database_paths.dart';
import 'package:path/path.dart' as p;

void main() {
  late Directory root;
  late Directory documents;
  late Directory localAppData;
  late Directory data;
  late File current;
  late File legacy;
  late File local;

  Future<File> resolve() => resolveWindowsDatabaseFile(
    documents: documents,
    localAppData: localAppData,
  );

  setUp(() async {
    root = await Directory.systemTemp.createTemp('kol-storage-test-');
    // Simulate a Documents known folder redirected outside the user profile.
    documents = await Directory(
      p.join(root.path, 'redirected', 'files'),
    ).create(recursive: true);
    localAppData = await Directory(p.join(root.path, 'Local')).create();
    data = Directory(p.join(localAppData.path, 'KolHaShiurim', 'data'));
    local = File(p.join(data.path, databaseName));
    current = File(p.join(documents.path, databaseName));
    legacy = File(p.join(documents.path, legacyDatabaseName));
  });

  tearDown(() => root.delete(recursive: true));

  test('fresh installs create and reuse an app-specific database', () async {
    expect((await resolve()).path, local.path);
    expect(await data.exists(), isTrue);
    final database = AppDatabase.forTesting(NativeDatabase(await resolve()));
    try {
      expect(await database.getAllUsers(), isEmpty);
      expect(await local.exists(), isTrue);
      expect((await resolve()).path, local.path);
      expect(await documents.list().isEmpty, isTrue);
    } finally {
      await database.close();
    }
  });

  test(
    'keeps the current database in redirected Documents over legacy',
    () async {
      await current.writeAsString('current');
      await legacy.writeAsString('legacy');
      expect((await resolve()).path, current.path);
      expect(await current.readAsString(), 'current');
      expect(await legacy.readAsString(), 'legacy');
      expect(await data.exists(), isFalse);
    },
  );

  test('keeps the legacy database in place with uncheckpointed WAL', () async {
    final wasSuppressed = driftRuntimeOptions.dontWarnAboutMultipleDatabases;
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    final writer = AppDatabase.forTesting(
      NativeDatabase(
        legacy,
        setup: (db) => db.execute('PRAGMA journal_mode=WAL;'),
      ),
    );
    try {
      await writer.insertUser(UsersCompanion.insert(name: 'Still in WAL'));
      expect(await File('${legacy.path}-wal').length(), greaterThan(0));
      final chosen = await resolve();
      expect(chosen.path, legacy.path);
      final reader = AppDatabase.forTesting(NativeDatabase(chosen));
      try {
        expect((await reader.getAllUsers()).single.name, 'Still in WAL');
        expect(await data.exists(), isFalse);
      } finally {
        await reader.close();
      }
    } finally {
      await writer.close();
      driftRuntimeOptions.dontWarnAboutMultipleDatabases = wasSuppressed;
    }
  });

  test('does not choose one of two databases across locations', () async {
    await current.writeAsString('documents');
    await data.create(recursive: true);
    await local.writeAsString('app data');
    await expectLater(resolve(), throwsA(isA<FileSystemException>()));
    expect(await current.readAsString(), 'documents');
    expect(await local.readAsString(), 'app data');
  });

  test(
    'does not create a new database if Documents cannot be listed',
    () async {
      await documents.delete();
      await expectLater(resolve(), throwsA(isA<FileSystemException>()));
      expect(await data.exists(), isFalse);
    },
  );

  test(
    'does not fall back if the app-data directory cannot be listed',
    () async {
      await current.writeAsString('documents');
      await data.parent.create();
      await File(data.path).writeAsString('not a directory');
      await expectLater(resolve(), throwsA(isA<FileSystemException>()));
      expect(await current.readAsString(), 'documents');
    },
  );

  test(
    'does not use an existing local database when Documents is unavailable',
    () async {
      await data.create(recursive: true);
      await local.writeAsString('app data');
      await documents.delete();
      await expectLater(resolve(), throwsA(isA<FileSystemException>()));
      expect(await local.readAsString(), 'app data');
    },
  );

  test('does not create a database over orphaned journal data', () async {
    final wal = File('${legacy.path}-wal');
    await wal.writeAsString('uncheckpointed data');
    await expectLater(resolve(), throwsA(isA<FileSystemException>()));
    expect(await data.exists(), isFalse);
    expect(await wal.readAsString(), 'uncheckpointed data');
  });
  test(
    'existing-only mode does not prepare a new database directory',
    () async {
      await expectLater(
        resolveWindowsDatabaseFile(
          documents: documents,
          localAppData: localAppData,
          requireExisting: true,
        ),
        throwsA(isA<FileSystemException>()),
      );
      expect(await data.exists(), isFalse);
    },
  );

  test('rejects a directory in place of a SQLite sidecar', () async {
    await current.writeAsString('unchanged database fixture');
    final sidecar = await Directory('${current.path}-journal').create();
    await expectLater(resolve(), throwsA(isA<FileSystemException>()));
    expect(await sidecar.exists(), isTrue);
    expect(await data.exists(), isFalse);
  });

  final symlinkSkip = Platform.isWindows
      ? 'Creating test symlinks needs optional Windows privileges'
      : false;
  test('permits redirection of the configured Documents directory', () async {
    await legacy.writeAsString('legacy');
    final alias = await Link(
      p.join(root.path, 'Documents'),
    ).create(documents.path);
    final selected = await resolveWindowsDatabaseFile(
      documents: Directory(alias.path),
      localAppData: localAppData,
    );
    expect(
      await FileSystemEntity.identical(selected.path, legacy.path),
      isTrue,
    );
  }, skip: symlinkSkip);

  for (final appRoot in [true, false]) {
    test(
      'rejects a redirected local app-owned folder (app root=$appRoot)',
      () async {
        final redirected = await Directory(p.join(root.path, 'other')).create();
        final path = appRoot ? data.parent.path : data.path;
        await Link(path).create(redirected.path, recursive: true);
        await expectLater(resolve(), throwsA(isA<FileSystemException>()));
        expect(await redirected.list().isEmpty, isTrue);
      },
      skip: symlinkSkip,
    );
  }

  for (final suffix in ['', '-wal', '-shm', '-journal']) {
    test('rejects redirects for the SQLite file family ($suffix)', () async {
      final fixture = await File(
        p.join(root.path, 'unrelated'),
      ).writeAsString('read-only fixture');
      await data.create(recursive: true);
      if (suffix.isNotEmpty) {
        await local.writeAsString('local database fixture');
      }
      await Link('${local.path}$suffix').create(fixture.path);
      await expectLater(resolve(), throwsA(isA<FileSystemException>()));
      expect(await fixture.readAsString(), 'read-only fixture');
    }, skip: symlinkSkip);
  }
}
