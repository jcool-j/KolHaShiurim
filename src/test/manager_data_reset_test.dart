import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' show LazyDatabase, Value, driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kol_hashiurim/core/database/database.dart';
import 'package:kol_hashiurim/core/database/database_paths.dart';
import 'package:kol_hashiurim/core/database/manager_data_reset.dart';
import 'package:kol_hashiurim/core/database/uploader_reset_guard.dart';
import 'package:path/path.dart' as p;

void main() {
  late Directory root;
  late Directory docs;
  late Directory local;
  late Directory target;
  late Directory source;
  late Directory stage;
  late Directory backups;
  late File dbFile;
  late AppDatabase db;
  const stagedName = '0123456789abcdef0123456789abcdef.mp3';
  late File staged;
  var guardCalls = 0;
  var uploaderBusy = false;

  final previousWarning = driftRuntimeOptions.dontWarnAboutMultipleDatabases;
  setUpAll(() => driftRuntimeOptions.dontWarnAboutMultipleDatabases = true);
  tearDownAll(
    () => driftRuntimeOptions.dontWarnAboutMultipleDatabases = previousWarning,
  );

  Future<void> prepare({String? oldName, bool legacyStaging = false}) async {
    if (oldName != null) await File(p.join(docs.path, oldName)).create();
    dbFile = await resolveWindowsDatabaseFile(
      documents: docs,
      localAppData: local,
    );
    db = AppDatabase.forTesting(
      NativeDatabase(
        dbFile,
        setup: (db) => db.execute('PRAGMA journal_mode=WAL'),
      ),
    );
    addTearDown(db.close);
    stage = await Directory(
      p.join(
        (legacyStaging ? docs : local).path,
        'KolHaShiurim',
        'waiting-room',
      ),
    ).create(recursive: true);
    staged = await File(
      p.join(stage.path, stagedName),
    ).writeAsString('staged audio');
    await File(
      p.join(target.path, stagedName),
    ).writeAsString('published audio');
    await File(p.join(source.path, stagedName)).writeAsString('source audio');
    final userId = await db
        .into(db.users)
        .insert(UsersCompanion.insert(name: 'User'));
    final rabbiId = await db
        .into(db.rabbis)
        .insert(RabbisCompanion.insert(name: 'Rabbi', targetPath: target.path));
    await db
        .into(db.devices)
        .insert(
          DevicesCompanion.insert(
            userId: userId,
            serialNumber: '1234-1234',
            sourcePath: source.path,
          ),
        );
    await db
        .into(db.waitingRoomRequests)
        .insert(
          WaitingRoomRequestsCompanion.insert(
            rabbiId: rabbiId,
            fileName: 'lesson.mp3',
            stagedName: stagedName,
            createdAt: DateTime.utc(2026),
          ),
        );
    await db
        .into(db.waitingRoomSettings)
        .insert(
          const WaitingRoomSettingsCompanion(
            id: Value(1),
            enabled: Value(true),
          ),
        );
    await db.getAppSettings();
    await db.updateAppSettings(
      const AppSettingsCompanion(
        adminPasswordVerifier: Value('test verifier'),
        allowDocuments: Value(true),
      ),
    );
  }

  ManagerDataReset reset() => ManagerDataReset(
    database: db,
    documents: docs,
    localAppData: local,
    withoutUploader: (action) async {
      guardCalls++;
      if (uploaderBusy) throw const UploaderResetBlocked();
      return action();
    },
  );

  setUp(() async {
    root = await Directory.systemTemp.createTemp('manager-reset-test-');
    addTearDown(() => root.delete(recursive: true));
    docs = await Directory(p.join(root.path, 'Documents')).create();
    local = await Directory(p.join(root.path, 'LocalAppData')).create();
    target = await Directory(p.join(root.path, 'lessons')).create();
    source = await Directory(p.join(root.path, 'usb')).create();
    backups = Directory(p.join(local.path, 'KolHaShiurim', 'reset-backups'));
    guardCalls = 0;
    uploaderBusy = false;
  });

  test('cancellation never takes the guard or changes files or rows', () async {
    await prepare();
    expect(
      await reset().run(
        confirmed: false,
        mayReset: (_) => throw StateError('must not check'),
      ),
      isNull,
    );
    expect(guardCalls, 0);
    expect(await backups.exists(), isFalse);
    expect((await db.getAllUsers()).single.name, 'User');
    expect(await staged.readAsString(), 'staged audio');
  });

  test(
    'active uploader or locked/unauthorized session causes no backup or writes',
    () async {
      await prepare();
      uploaderBusy = true;
      await expectLater(
        reset().run(confirmed: true, mayReset: (_) => true),
        throwsA(isA<UploaderResetBlocked>()),
      );
      uploaderBusy = false;
      await expectLater(
        reset().run(confirmed: true, mayReset: (_) => false),
        throwsA(isA<ManagerResetUnauthorized>()),
      );
      expect(await backups.exists(), isFalse);
      expect((await db.getAllUsers()).single.name, 'User');
    },
  );

  for (final dbName in [null, databaseName, legacyDatabaseName]) {
    test(
      'backs up WAL, resets only DB tables and recovers staged bytes ($dbName)',
      () async {
        final legacyStaging = dbName == legacyDatabaseName;
        await prepare(oldName: dbName, legacyStaging: legacyStaging);
        expect(await File('${dbFile.path}-wal').exists(), isTrue);
        final previousBackup = await Directory(
          p.join(backups.path, 'reset-previous'),
        ).create(recursive: true);
        final toPreserve = await File(
          p.join(previousBackup.path, 'database.sqlite'),
        ).writeAsString('old backup');
        final backup = (await reset().run(
          confirmed: true,
          mayReset: (verifier) => verifier == 'test verifier',
        ))!;
        expect(guardCalls, 1);
        expect(await db.getAllUsers(), isEmpty);
        expect(await db.select(db.devices).get(), isEmpty);
        expect(await db.select(db.rabbis).get(), isEmpty);
        expect(await db.select(db.waitingRoomRequests).get(), isEmpty);
        expect(await db.select(db.waitingRoomSettings).get(), isEmpty);
        final settings = await db.getAppSettings();
        expect(settings.allowDocuments, isFalse);
        expect(settings.adminPasswordVerifier, isNull);
        expect(await dbFile.exists(), isTrue);
        expect(await toPreserve.readAsString(), 'old backup');
        expect(await staged.readAsString(), 'staged audio');
        expect(
          await File(p.join(target.path, stagedName)).readAsString(),
          'published audio',
        );
        expect(
          await File(p.join(source.path, stagedName)).readAsString(),
          'source audio',
        );

        final manifest =
            jsonDecode(
                  await File(
                    p.join(backup.path, 'COMPLETED.json'),
                  ).readAsString(),
                )
                as Map;
        expect(
          p.equals(manifest['restoreDatabaseTo'] as String, dbFile.path),
          isTrue,
        );
        final copy = (manifest['staging'] as List).single as Map;
        expect(copy['restoreTo'], staged.path);
        expect(
          await File(
            p.join(backup.path, copy['file'] as String),
          ).readAsString(),
          'staged audio',
        );
        final restored = AppDatabase.forTesting(
          NativeDatabase(File(p.join(backup.path, 'database.sqlite'))),
        );
        try {
          expect((await restored.getAllUsers()).single.name, 'User');
          expect(
            (await restored.getAppSettings()).adminPasswordVerifier,
            'test verifier',
          );
          expect(
            (await restored.select(restored.waitingRoomRequests).get())
                .single
                .stagedName,
            stagedName,
          );
        } finally {
          await restored.close();
        }
      },
    );
  }

  test('missing pending staging aborts before touching active data', () async {
    await prepare();
    await staged.delete();
    await expectLater(
      reset().run(confirmed: true, mayReset: (_) => true),
      throwsA(
        isA<ManagerResetFailed>().having(
          (e) => e.completeBackup,
          'completeBackup',
          isNull,
        ),
      ),
    );
    expect((await db.getAllUsers()).single.name, 'User');
    expect(await db.select(db.waitingRoomRequests).get(), hasLength(1));
    final contents = await backups
        .list(recursive: true)
        .map((entry) => p.basename(entry.path))
        .toList();
    expect(contents, isNot(contains('COMPLETED.json')));
  });

  test(
    'failed reset rolls back table changes and keeps completed backup',
    () async {
      await prepare();
      await db.customStatement(
        "CREATE TRIGGER reject_reset BEFORE DELETE ON users BEGIN SELECT RAISE(ABORT, 'test failure'); END",
      );
      await expectLater(
        reset().run(confirmed: true, mayReset: (_) => true),
        throwsA(
          isA<ManagerResetFailed>().having(
            (e) => e.completeBackup,
            'completeBackup',
            isNotNull,
          ),
        ),
      );
      expect((await db.getAllUsers()).single.name, 'User');
      expect(await db.select(db.waitingRoomRequests).get(), hasLength(1));
      expect(await db.select(db.devices).get(), hasLength(1));
      expect(await staged.readAsString(), 'staged audio');
    },
  );

  test('does not write a backup into a lesson destination', () async {
    await prepare();
    await db
        .update(db.rabbis)
        .write(RabbisCompanion(targetPath: Value(backups.path)));
    await expectLater(
      reset().run(confirmed: true, mayReset: (_) => true),
      throwsA(isA<ManagerResetFailed>()),
    );
    expect(await backups.exists(), isFalse);
    expect((await db.getAllUsers()).single.name, 'User');
  });

  test('does not switch to or touch a competing database', () async {
    await prepare();
    final competing = await File(
      p.join(docs.path, legacyDatabaseName),
    ).writeAsString('another database');
    await expectLater(
      reset().run(confirmed: true, mayReset: (_) => true),
      throwsA(isA<ManagerResetFailed>()),
    );
    expect(await competing.readAsString(), 'another database');
    expect(await backups.exists(), isFalse);
    expect((await db.getAllUsers()).single.name, 'User');
  });
  test(
    'session lost during reset rolls back even after deletes were issued',
    () async {
      await prepare();
      var checks = 0;
      await expectLater(
        reset().run(confirmed: true, mayReset: (_) => ++checks < 3),
        throwsA(
          isA<ManagerResetFailed>().having(
            (e) => e.completeBackup,
            'completeBackup',
            isNotNull,
          ),
        ),
      );
      expect((await db.getAllUsers()).single.name, 'User');
      expect(
        (await db.getAppSettings()).adminPasswordVerifier,
        'test verifier',
      );
      expect(await db.select(db.waitingRoomRequests).get(), hasLength(1));
    },
  );

  test('invalid backup directory causes no reset or external writes', () async {
    await prepare();
    final marker = await File(
      backups.path,
    ).writeAsString('existing private file');
    await expectLater(
      reset().run(confirmed: true, mayReset: (_) => true),
      throwsA(isA<ManagerResetFailed>()),
    );
    expect(await marker.readAsString(), 'existing private file');
    expect((await db.getAllUsers()).single.name, 'User');
  });

  test(
    'will not read recordings through a redirected private staging directory',
    () async {
      await prepare();
      await stage.delete(recursive: true);
      await Link(stage.path).create(target.path);
      await expectLater(
        reset().run(confirmed: true, mayReset: (_) => true),
        throwsA(isA<ManagerResetFailed>()),
      );
      expect(
        await File(p.join(target.path, stagedName)).readAsString(),
        'published audio',
      );
      expect((await db.getAllUsers()).single.name, 'User');
    },
    skip: Platform.isWindows
        ? 'Creating test symlinks needs optional Windows privileges'
        : false,
  );
  test('unsafe sidecar stops reset before the lazy connection opens', () async {
    final file = await resolveWindowsDatabaseFile(
      documents: docs,
      localAppData: local,
    );
    await file.create();
    await Directory('${file.path}-journal').create();
    var opened = false;
    db = AppDatabase.forTesting(
      LazyDatabase(() async {
        opened = true;
        return NativeDatabase.memory();
      }),
    );
    addTearDown(db.close);
    await expectLater(
      reset().run(confirmed: true, mayReset: (_) => true),
      throwsA(
        isA<ManagerResetFailed>().having(
          (e) => e.cause,
          'cause',
          isA<FileSystemException>(),
        ),
      ),
    );
    expect(opened, isFalse);
    expect(await backups.exists(), isFalse);
  });
}
