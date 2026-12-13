import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kol_hashiurim/core/database/database.dart';
import 'package:kol_hashiurim/core/providers/providers.dart';
import 'package:kol_hashiurim/features/user_panel/screens/file_manager_screen.dart';
import 'package:kol_hashiurim/models/app_user.dart';
import 'package:path/path.dart' as p;

import 'helpers/test_log_service.dart';

class _FixtureAuth extends AuthStateNotifier {
  _FixtureAuth(super.ref, User user) : super(enableDevicePolling: false) {
    state = AppUserState.user(user: user);
  }
}

Future<void> _waitFor(WidgetTester tester, Finder finder) async {
  for (var i = 0; i < 40; i++) {
    await tester.pump(const Duration(milliseconds: 25));
    if (finder.evaluate().isNotEmpty) return;
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 25)),
    );
  }
  expect(finder, findsOneWidget);
}

void main() {
  testWidgets(
    'Windows file manager uses ordinary folders and ignores junction aliases',
    (tester) async {
      final fixture = Directory.systemTemp.createTempSync('khs-reparse-');
      final ordinary = Directory(p.join(fixture.path, 'Ordinary'))
        ..createSync();
      final target = Directory(p.join(fixture.path, 'SyntheticTarget'))
        ..createSync();
      final marker = File(p.join(target.path, 'Marker.txt'))
        ..writeAsStringSync('synthetic target');
      final junction = p.join(fixture.path, 'JunctionAlias');
      // Both the junction and its target are inside this disposable fixture.
      // No admin rights, redirected folders or user data are involved.
      final made = Process.runSync(
        'powershell.exe',
        [
          '-NoProfile',
          '-NonInteractive',
          '-Command',
          'New-Item -ItemType Junction -Path \$env:KHS_SMOKE_JUNCTION '
              '-Target \$env:KHS_SMOKE_TARGET -ErrorAction Stop | Out-Null',
        ],
        environment: {
          'KHS_SMOKE_JUNCTION': junction,
          'KHS_SMOKE_TARGET': target.path,
        },
      );
      // Dart's Windows recursive delete treats junctions as entries, not
      // directories to recurse into. The fixture is isolated either way.
      addTearDown(() => fixture.deleteSync(recursive: true));
      expect(made.exitCode, 0, reason: '${made.stdout}\n${made.stderr}');
      expect(File(p.join(junction, 'Marker.txt')).existsSync(), isTrue);

      final database = AppDatabase.forTesting(NativeDatabase.memory());
      addTearDown(database.close);
      late User user;
      late List<ManageableRoot> roots;
      await tester.runAsync(() async {
        final userId = await database.insertUser(
          UsersCompanion.insert(name: 'Synthetic user'),
        );
        final rabbiId = await database.insertRabbi(
          RabbisCompanion.insert(
            name: 'Synthetic root',
            targetPath: fixture.path,
          ),
        );
        await database.setPermissionsForUser(
          userId,
          {rabbiId: []},
          manageFilesByRabbi: {rabbiId: true},
        );
        user = User(
          id: userId,
          name: 'Synthetic user',
          signInMethod: SignInMethod.passwordOnly,
          isDisabled: false,
        );
        roots = manageableRootsFor(
          await database.currentUploadPermissions(userId),
        );
      });
      expect(roots, hasLength(1));
      await tester.runAsync(() async {
        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              databaseProvider.overrideWithValue(database),
              logServiceProvider.overrideWithValue(TestLogService()),
              authStateProvider.overrideWith((ref) => _FixtureAuth(ref, user)),
            ],
            child: MaterialApp(home: FileManagerScreen(roots: roots)),
          ),
        );
        await Future<void>.delayed(const Duration(milliseconds: 100));
      });
      await _waitFor(tester, find.text('Ordinary'));
      expect(find.text('JunctionAlias'), findsNothing);
      await tester.runAsync(() async {
        await tester.tap(find.text('Ordinary'));
        await tester.pump();
        await Future<void>.delayed(const Duration(milliseconds: 100));
      });
      await _waitFor(tester, find.text('התיקייה ריקה'));
      await tester.tap(find.byTooltip('תיקייה חדשה'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));
      await tester.enterText(find.byType(TextField), 'Created here');
      await tester.runAsync(() async {
        await tester.tap(find.text('אישור'));
        await tester.pump();
        await Future<void>.delayed(const Duration(milliseconds: 100));
      });
      await _waitFor(tester, find.text('Created here'));
      expect(
        Directory(p.join(ordinary.path, 'Created here')).existsSync(),
        isTrue,
      );
      expect(target.listSync().map((entry) => p.basename(entry.path)), [
        'Marker.txt',
      ]);
      expect(marker.readAsStringSync(), 'synthetic target');
      await tester.pumpWidget(const SizedBox.shrink());
    },
    skip:
        !Platform.isWindows ||
        Platform.environment['RUNNER_ENVIRONMENT'] != 'github-hosted' ||
        Platform.environment['GITHUB_ACTIONS'] != 'true',
  );
}
