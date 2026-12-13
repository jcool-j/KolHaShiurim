import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kol_hashiurim/core/app_mode.dart';
import 'package:kol_hashiurim/core/database/database.dart';
import 'package:kol_hashiurim/core/providers/providers.dart';
import 'package:kol_hashiurim/core/router/router.dart';
import 'package:kol_hashiurim/features/user_panel/screens/file_manager_screen.dart';
import 'package:kol_hashiurim/features/waiting_room/waiting_room_providers.dart';
import 'package:kol_hashiurim/models/app_user.dart';
import 'package:kol_hashiurim/models/device_info.dart';
import 'package:path/path.dart' as path;

import 'helpers/test_log_service.dart';
import 'helpers/test_preview_audio.dart';

class _TestAuth extends AuthStateNotifier {
  _TestAuth(super.ref) : super(enableDevicePolling: false);

  void setSession(AppUserState session) => state = session;
}

class _PlaybackLog extends TestLogService {
  final warnings = <String>[];

  @override
  Future<void> logWarning(String message) async => warnings.add(message);
}

class _GatedPermissionsDatabase extends AppDatabase {
  _GatedPermissionsDatabase(super.executor) : super.forTesting();

  Completer<void>? nextPermissionRead;
  int startedReads = 0;

  @override
  Future<List<UserPermissionInfo>> currentUploadPermissions(int userId) async {
    startedReads++;
    final gate = nextPermissionRead;
    nextPermissionRead = null;
    await gate?.future;
    return super.currentUploadPermissions(userId);
  }
}

Future<void> _pumpUntil(WidgetTester tester, Finder finder) async {
  for (var attempt = 0; attempt < 30; attempt++) {
    await tester.pump(const Duration(milliseconds: 20));
    if (finder.evaluate().isNotEmpty) return;
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 20)),
    );
  }
  expect(
    finder,
    findsOneWidget,
    reason: tester
        .widgetList<Text>(find.byType(Text))
        .map((text) => text.data)
        .join(" / "),
  );
}

void main() {
  testWidgets(
    'uploader shows management only for full grants and exits on revocation',
    (tester) async {
      final base = Directory.systemTemp.createTempSync(
        'khs-folder-management-',
      );
      final allowed = Directory(path.join(base.path, 'Weekly'))..createSync();
      File(path.join(allowed.path, 'One.mp3')).writeAsStringSync('lesson');
      File(path.join(base.path, 'Other.mp3')).writeAsStringSync('other lesson');
      addTearDown(() => base.deleteSync(recursive: true));
      final dataDirectory = Directory.systemTemp.createTempSync('khs-grants-');
      addTearDown(() => dataDirectory.deleteSync(recursive: true));
      final dbFile = File(path.join(dataDirectory.path, 'test.db'));
      final database = AppDatabase.forTesting(NativeDatabase(dbFile));
      final managerDb = AppDatabase.forTesting(NativeDatabase(dbFile));
      late int userId;
      late int rabbiId;
      await tester.runAsync(() async {
        await database.getAppSettings();
        userId = await database.insertUser(UsersCompanion.insert(name: 'User'));
        rabbiId = await database.insertRabbi(
          RabbisCompanion.insert(name: 'Rabbi', targetPath: base.path),
        );
        await database.setPermissionsForUser(userId, {
          rabbiId: ['Weekly'],
        });
      });
      final container = ProviderContainer(
        overrides: [
          appModeProvider.overrideWithValue(AppMode.uploader),
          databaseProvider.overrideWithValue(database),
          logServiceProvider.overrideWithValue(TestLogService()),
          authStateProvider.overrideWith(_TestAuth.new),
          connectedDevicesProvider.overrideWith(
            (_) => Stream.value(const <ConnectedDeviceInfo>[]),
          ),
          waitingRoomAvailabilityProvider.overrideWith(
            (_) => Stream.value((enabled: false, reviewerEnabled: false)),
          ),
        ],
      );
      final router = container.read(routerProvider);
      addTearDown(() async {
        container.dispose();
        router.dispose();
        await database.close();
        await managerDb.close();
      });
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp.router(routerConfig: router),
        ),
      );
      final manage = find.widgetWithText(TextButton, 'ניהול קבצים');
      expect(manage, findsNothing);
      final auth = container.read(authStateProvider.notifier) as _TestAuth;
      auth.setSession(
        AppUserState.user(
          user: User(
            id: userId,
            name: 'User',
            signInMethod: SignInMethod.passwordOnly,
            isDisabled: false,
          ),
        ),
      );
      await _pumpUntil(tester, find.textContaining('שלום, User'));
      await tester.pumpAndSettle();
      expect(manage, findsNothing);

      Future<void> setPermission(bool full) => database.setPermissionsForUser(
        userId,
        {
          rabbiId: ['Weekly'],
        },
        manageFilesByRabbi: {rabbiId: full},
      );
      await tester.runAsync(() => setPermission(true));
      await _pumpUntil(tester, manage);
      await tester.runAsync(() async {
        await tester.tap(manage);
        await tester.pump();
        await Future<void>.delayed(const Duration(milliseconds: 100));
      });
      await _pumpUntil(tester, find.text('One.mp3'));
      expect(find.text('Other.mp3'), findsNothing);
      expect(find.byType(FileManagerScreen), findsOneWidget);

      await tester.tap(find.byTooltip('תיקייה חדשה'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));
      await tester.enterText(find.byType(TextField), 'New folder');
      await tester.runAsync(() async {
        await tester.tap(find.text('אישור'));
        await tester.pump();
        await Future<void>.delayed(const Duration(milliseconds: 100));
      });
      await _pumpUntil(tester, find.text('New folder'));
      await tester.pump(const Duration(milliseconds: 250));
      expect(
        Directory(path.join(allowed.path, 'New folder')).existsSync(),
        isTrue,
      );
      expect(
        Directory(path.join(base.path, 'New folder')).existsSync(),
        isFalse,
      );

      await tester.tap(find.byType(BackButton));
      await _pumpUntil(tester, manage);
      await tester.runAsync(() async {
        await tester.tap(manage);
        await tester.pump();
        await Future<void>.delayed(const Duration(milliseconds: 100));
      });
      await _pumpUntil(tester, find.text('New folder'));
      final addFolder = find.widgetWithIcon(
        IconButton,
        Icons.create_new_folder_outlined,
      );
      expect(tester.widget<IconButton>(addFolder).onPressed, isNotNull);
      await tester.tap(addFolder);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));
      await tester.enterText(find.byType(TextField), 'No longer allowed');
      // A second SQLite connection does not update the uploader's Drift stream.
      await tester.runAsync(
        () => managerDb.setPermissionsForUser(
          userId,
          {
            rabbiId: ['Weekly'],
          },
          manageFilesByRabbi: {rabbiId: false},
        ),
      );
      await tester.runAsync(() async {
        await tester.tap(find.text('אישור'));
        await tester.pump();
        await Future<void>.delayed(const Duration(milliseconds: 100));
      });
      await _pumpUntil(tester, find.textContaining('שלום, User'));
      expect(find.text('One.mp3'), findsNothing);
      // The fresh query has denied the current snapshot; even a refresh
      // that is still in flight must not render that old button again.
      await tester.pump(const Duration(milliseconds: 250));
      expect(manage, findsNothing);
      expect(find.byType(FileManagerScreen), findsNothing);
      expect(
        Directory(path.join(allowed.path, 'No longer allowed')).existsSync(),
        isFalse,
      );
      await tester.runAsync(() => setPermission(true));
      await _pumpUntil(tester, manage);
      await tester.runAsync(() async {
        await tester.tap(manage);
        await tester.pump();
        await Future<void>.delayed(const Duration(milliseconds: 100));
      });
      await _pumpUntil(tester, find.text('One.mp3'));
      await tester.runAsync(() => setPermission(false));
      await _pumpUntil(tester, find.textContaining('שלום, User'));
      expect(manage, findsNothing);
      expect(find.byType(FileManagerScreen), findsNothing);

      await tester.runAsync(() => setPermission(true));
      await _pumpUntil(tester, manage);
      await tester.runAsync(() async {
        await tester.tap(manage);
        await tester.pump();
        await Future<void>.delayed(const Duration(milliseconds: 100));
      });
      await _pumpUntil(tester, find.text('One.mp3'));
      auth.setSession(const AppUserState.loggedOut());
      await _pumpUntil(tester, find.text('התחברות להעלאה'));
      expect(manage, findsNothing);
      expect(find.byType(FileManagerScreen), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets('read-only managed preview checks scope and disposes playback', (
    tester,
  ) async {
    final audio = TestPreviewAudio();
    addTearDown(audio.tearDown);
    final base = Directory.systemTemp.createTempSync('khs-preview-');
    addTearDown(() => base.deleteSync(recursive: true));
    final allowed = Directory(path.join(base.path, 'Weekly'))..createSync();
    final subfolder = Directory(path.join(allowed.path, 'Archive.mp3'))
      ..createSync();
    final lesson = File(path.join(allowed.path, 'שיעור + #1.MP3'))
      ..writeAsStringSync('lesson');
    // A playable PCM WAV with a header the wizard normally normalizes.
    final wave = File(path.join(allowed.path, 'Recorded.wav'));
    final waveBytes = ByteData(16044)
      ..setUint32(0, 0x52494646) // RIFF
      ..setUint32(4, 16036, Endian.little)
      ..setUint32(8, 0x57415645) // WAVE
      ..setUint32(12, 0x666d7420) // fmt
      ..setUint32(16, 16, Endian.little)
      ..setUint16(20, 1, Endian.little)
      ..setUint16(22, 1, Endian.little)
      ..setUint32(24, 8000, Endian.little)
      ..setUint32(28, 16000, Endian.little)
      ..setUint16(32, 2, Endian.little)
      ..setUint16(34, 16, Endian.little)
      ..setUint32(36, 0x64617461); // data (size intentionally zero)
    wave.writeAsBytesSync(waveBytes.buffer.asUint8List());
    final notes = File(path.join(allowed.path, 'Notes.pdf'))
      ..writeAsStringSync('notes');
    final outside = File(path.join(base.path, 'Outside.mp3'))
      ..writeAsStringSync('outside');
    final linkPath = path.join(allowed.path, 'Alias.mp3');
    if (!Platform.isWindows) Link(linkPath).createSync(outside.path);
    final dbFile = File(path.join(base.path, 'test.db'));
    final uploaderDb = _GatedPermissionsDatabase(NativeDatabase(dbFile));
    final managerDb = AppDatabase.forTesting(NativeDatabase(dbFile));
    addTearDown(() async {
      await uploaderDb.close();
      await managerDb.close();
    });
    late int userId;
    late int rabbiId;
    late List<ManageableRoot> roots;
    Future<void> setGrant(AppDatabase database, bool manage) =>
        database.setPermissionsForUser(
          userId,
          {
            rabbiId: ['Weekly'],
          },
          manageFilesByRabbi: {rabbiId: manage},
        );
    await tester.runAsync(() async {
      await uploaderDb.getAppSettings();
      userId = await uploaderDb.insertUser(UsersCompanion.insert(name: 'User'));
      rabbiId = await uploaderDb.insertRabbi(
        RabbisCompanion.insert(name: 'Rabbi', targetPath: base.path),
      );
      await setGrant(uploaderDb, true);
      roots = manageableRootsFor(
        await uploaderDb.currentUploadPermissions(userId),
      );
    });
    final user = User(
      id: userId,
      name: 'User',
      signInMethod: SignInMethod.passwordOnly,
      isDisabled: false,
    );
    final log = _PlaybackLog();
    final container = ProviderContainer(
      overrides: [
        databaseProvider.overrideWithValue(uploaderDb),
        logServiceProvider.overrideWithValue(log),
        authStateProvider.overrideWith(
          (ref) => _TestAuth(ref)..setSession(AppUserState.user(user: user)),
        ),
      ],
    );
    addTearDown(container.dispose);
    var lost = 0;
    var generation = 0;
    Future<void> openManager() async {
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            home: FileManagerScreen(
              key: ValueKey(++generation),
              roots: roots,
              onAuthorizationLost: () => lost++,
            ),
          ),
        ),
      );
      await _pumpUntil(tester, find.text(path.basename(lesson.path)));
    }

    final allPreviews = find.byTooltip('האזנה לשיעור');
    Finder previewFor(File file) => find.descendant(
      of: find.widgetWithText(ListTile, path.basename(file.path)),
      matching: allPreviews,
    );
    final listen = previewFor(lesson);
    final close = find.byTooltip('סגירת האזנה');
    final play = find.byTooltip('נגן');
    final pause = find.byTooltip('השהה');
    final stop = find.byTooltip('עצור');
    Future<void> openPlayer() async {
      await tester.tap(listen);
      await _pumpUntil(tester, play);
    }

    Future<void> expectDisposed(String id) async {
      for (
        var attempt = 0;
        attempt < 10 && !audio.disposed.contains(id);
        attempt++
      ) {
        await tester.pump(const Duration(milliseconds: 10));
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
      }
      expect(close, findsNothing);
      expect(audio.disposed, contains(id));
    }

    await openManager();
    expect(allPreviews, findsNWidgets(2));
    expect(find.text(path.basename(notes.path)), findsOneWidget);
    expect(find.text(path.basename(subfolder.path)), findsOneWidget);
    expect(find.text(path.basename(outside.path)), findsNothing);
    expect(find.text(path.basename(linkPath)), findsNothing);

    await tester.tap(previewFor(wave));
    await _pumpUntil(tester, play);
    expect(audio.opened.single, Uri.file(wave.path));
    final wavPlayer = audio.latestPlayerId!;
    await tester.tap(close);
    await expectDisposed(wavPlayer);
    expect(wave.readAsBytesSync(), waveBytes.buffer.asUint8List());

    audio.failLoad = true;
    await tester.tap(listen);
    await _pumpUntil(tester, find.text('לא ניתן לנגן את הקובץ'));
    expect(play, findsNothing);
    await tester.tap(close);
    await expectDisposed(audio.latestPlayerId!);
    audio.failLoad = false;

    audio.failDecoderWhileOpening = true;
    await tester.tap(listen);
    await _pumpUntil(tester, find.text('לא ניתן לנגן את הקובץ'));
    expect(find.text('טוען את קובץ השמע…'), findsNothing);
    expect(
      log.warnings.last,
      'Managed audio preview: decoder error (-1) [MediaFailed]',
    );
    expect(log.warnings.join(), isNot(contains('fixture-only path detail')));
    expect(play, findsNothing);
    // Async decoder failure must release the native source without keeping
    // it open until the user dismisses the error panel.
    final failedPlayer = audio.latestPlayerId!;
    for (
      var attempt = 0;
      attempt < 10 && !audio.disposed.contains(failedPlayer);
      attempt++
    ) {
      await tester.pump(const Duration(milliseconds: 10));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
    }
    expect(audio.disposed, contains(failedPlayer));
    await tester.tap(close);
    await tester.pump();
    await expectDisposed(failedPlayer);
    audio.failDecoderWhileOpening = false;

    if (!Platform.isWindows) {
      // Replace a listed, ordinary file before the action can open it.
      lesson.deleteSync();
      Link(lesson.path).createSync(outside.path);
      final previousOpens = audio.opened.length;
      await tester.tap(listen);
      await _pumpUntil(tester, find.text('הקובץ אינו זמין להאזנה בתיקייה זו.'));
      expect(audio.opened, hasLength(previousOpens));
      Link(lesson.path).deleteSync();
      lesson.writeAsStringSync('lesson');
    }

    await openPlayer();
    final firstPlayer = audio.latestPlayerId!;
    expect(audio.opened.last, Uri.file(lesson.path));
    await tester.tap(find.text('1.0x'));
    await tester.pump();
    await tester.tap(find.text('1.5x'));
    await _pumpUntil(tester, find.text('1.5x'));
    expect(close, findsOneWidget);
    expect(audio.latestPlayerId, firstPlayer);
    expect(audio.controls.last, 'setSpeed');
    await tester.tap(play);
    await _pumpUntil(tester, pause);
    await tester.tap(pause);
    await _pumpUntil(tester, play);
    for (
      var attempt = 0;
      attempt < 10 && !audio.controls.contains('pause');
      attempt++
    ) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await tester.pump();
    }
    await tester.tap(stop);
    await tester.pump();
    expect(audio.controls, containsAllInOrder(['play', 'pause', 'seek']));
    await tester.tap(find.text(path.basename(subfolder.path)));
    await _pumpUntil(tester, find.text('התיקייה ריקה'));
    await expectDisposed(firstPlayer);

    await tester.tap(find.byTooltip('תיקיית אב'));
    await _pumpUntil(tester, listen);
    await openPlayer();
    final logoutPlayer = audio.latestPlayerId!;
    final auth = container.read(authStateProvider.notifier) as _TestAuth;
    auth.setSession(const AppUserState.loggedOut());
    await expectDisposed(logoutPlayer);
    auth.setSession(AppUserState.user(user: user));

    await openManager();
    await openPlayer();
    final revokedPlayer = audio.latestPlayerId!;
    await tester.runAsync(() => setGrant(managerDb, false));
    // No widget tap: the active preview rechecks the separate connection.
    await tester.pump(const Duration(seconds: 2));
    await _pumpUntil(tester, find.text('אין עוד הרשאה לניהול התיקייה.'));
    await expectDisposed(revokedPlayer);
    expect(lost, 1);

    // Revoke after loading the list but before clicking its preview action.
    await tester.runAsync(() => setGrant(managerDb, true));
    await openManager();
    await tester.runAsync(() => setGrant(managerDb, false));
    final previousOpens = audio.opened.length;
    await tester.tap(listen);
    await _pumpUntil(tester, find.text('אין עוד הרשאה לניהול התיקייה.'));
    expect(audio.opened, hasLength(previousOpens));
    expect(lost, 2);
    expect(lesson.readAsStringSync(), 'lesson');
    expect(notes.readAsStringSync(), 'notes');
    expect(outside.readAsStringSync(), 'outside');

    await tester.runAsync(() => setGrant(managerDb, true));
    await openManager();
    await openPlayer();
    final inFlightPlayer = audio.latestPlayerId!;
    final gate = Completer<void>();
    uploaderDb.nextPermissionRead = gate;
    final count = uploaderDb.startedReads;
    await tester.pump(const Duration(seconds: 2));
    expect(uploaderDb.startedReads, count + 1);
    expect(uploaderDb.nextPermissionRead, isNull);
    // Cancel with a permission read still in flight, then let that exact read
    // finish. It may not reschedule polling or touch the unmounted widget.
    await tester.pumpWidget(const SizedBox.shrink());
    await expectDisposed(inFlightPlayer);
    gate.complete();
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 30)),
    );
    await tester.pump(const Duration(seconds: 4));
    expect(uploaderDb.startedReads, count + 1);
    expect(tester.takeException(), isNull);
  });
}
