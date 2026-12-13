import 'dart:io';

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

class _TestAuth extends AuthStateNotifier {
  _TestAuth(super.ref) : super(enableDevicePolling: false);

  void setSession(AppUserState session) => state = session;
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
}
