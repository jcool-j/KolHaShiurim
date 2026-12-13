import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kol_hashiurim/core/app_mode.dart';
import 'package:kol_hashiurim/core/providers/providers.dart';
import 'package:kol_hashiurim/features/admin_panel/widgets/manager_reset_dialog.dart';
import 'package:kol_hashiurim/models/app_user.dart';

import 'helpers/test_log_service.dart';

class TestAuth extends AuthStateNotifier {
  TestAuth(super.ref, AppUserState initial)
    : super(enableDevicePolling: false) {
    state = initial;
  }
}

void main() {
  const resetTitle = 'איפוס נתוני התוכנה';
  const admin = AppUserState.admin();
  for (final (mode, session, unlocked, visible) in [
    (AppMode.uploader, admin, true, false),
    (AppMode.manager, const AppUserState.loggedOut(), true, false),
    (AppMode.manager, admin, false, false),
    (AppMode.manager, admin, true, true),
  ]) {
    testWidgets('reset gate: $mode $session unlocked=$unlocked', (
      tester,
    ) async {
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            appModeProvider.overrideWithValue(mode),
            managerResetAvailableProvider.overrideWithValue(true),
            authStateProvider.overrideWith((ref) => TestAuth(ref, session)),
            adminUnlockedProvider.overrideWith((_) => unlocked),
            logServiceProvider.overrideWithValue(TestLogService()),
            databaseProvider.overrideWith(
              (_) => throw StateError('Must not open DB without confirmation'),
            ),
          ],
          child: const MaterialApp(
            locale: Locale('he', 'IL'),
            supportedLocales: [Locale('he', 'IL')],
            localizationsDelegates: GlobalMaterialLocalizations.delegates,
            home: Scaffold(body: ManagerResetTile(verifier: 'test verifier')),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text(resetTitle), visible ? findsOneWidget : findsNothing);
      if (visible) {
        await tester.tap(find.text(resetTitle));
        await tester.pumpAndSettle();
        expect(find.text('לאפס את נתוני התוכנה?'), findsOneWidget);
        expect(find.text('גבה ואפס'), findsOneWidget);
        await tester.tap(find.text('ביטול'));
        await tester.pumpAndSettle();
        expect(find.byType(AlertDialog), findsNothing);
      }
    });
  }
}
