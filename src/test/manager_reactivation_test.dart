import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kol_hashiurim/core/database/database.dart';
import 'package:kol_hashiurim/core/providers/providers.dart';
import 'package:kol_hashiurim/core/router/router.dart';
import 'package:kol_hashiurim/features/admin_panel/widgets/admin_lock_screen.dart';
import 'package:kol_hashiurim/tray/manager_activation.dart';
import 'package:kol_hashiurim/tray/tray_initializer.dart';
import 'package:kol_hashiurim/tray/window_actions.dart';

import 'helpers/test_log_service.dart';

void main() {
  for (final useTray in [false, true]) {
    final source = useTray ? 'tray click' : 'shortcut message';
    testWidgets('$source restores the lock without old admin dialogs', (
      tester,
    ) async {
      const settings = AppSetting(
        id: 1,
        convertToMp3: false,
        mp3Bitrate: 128,
        allowDocuments: false,
        adminPasswordVerifier: 'configured-test-verifier',
      );
      final container = ProviderContainer(
        overrides: [
          logServiceProvider.overrideWithValue(TestLogService()),
          appSettingsProvider.overrideWith((_) => Stream.value(settings)),
          allUsersProvider.overrideWith((_) => Stream.value(const <User>[])),
        ],
      );
      final router = container.read(routerProvider);
      final auth = container.read(authStateProvider.notifier);
      final messenger = tester.binding.defaultBinaryMessenger;
      const windowChannel = MethodChannel('window_manager');
      const screenChannel = MethodChannel(
        'dev.leanflutter.plugins/screen_retriever',
      );
      const display = {
        'id': 'test-display',
        'size': {'width': 1280.0, 'height': 720.0},
        'visiblePosition': {'dx': 0.0, 'dy': 0.0},
      };
      final visibilityChanges = <String>[];
      messenger.setMockMethodCallHandler(windowChannel, (call) async {
        switch (call.method) {
          case 'isFullScreen':
          case 'isMinimized':
            return false;
          case 'getBounds':
            return {'x': 0.0, 'y': 0.0, 'width': 800.0, 'height': 600.0};
          case 'hide':
          case 'show':
            visibilityChanges.add(call.method);
        }
        return null;
      });
      messenger.setMockMethodCallHandler(screenChannel, (call) async {
        switch (call.method) {
          case 'getPrimaryDisplay':
            return display;
          case 'getAllDisplays':
            return {
              'displays': [display],
            };
          case 'getCursorScreenPoint':
            return {'dx': 0.0, 'dy': 0.0};
        }
        throw MissingPluginException(call.method);
      });
      WindowActions.router = router;
      listenForManagerActivation(auth.loginAsAdmin);
      addTearDown(() {
        managerActivationChannel.setMethodCallHandler(null);
        router.dispose();
        container.dispose();
      });
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp.router(routerConfig: router),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byType(AdminLockScreen), findsOneWidget);
      await auth.loginAsAdmin();
      container.read(adminUnlockedProvider.notifier).state = true;
      await tester.pumpAndSettle();
      final context = tester.element(find.text('מספרים סידוריים של התקנים'));
      final result = showDialog<bool>(
        context: context,
        barrierDismissible: false,
        builder: (_) =>
            const AlertDialog(content: Text('Private admin dialog')),
      );
      await tester.pumpAndSettle();
      expect(find.text('Private admin dialog'), findsOneWidget);

      if (useTray) {
        // Also cover a dialog whose reverse animation has already begun.
        router.routerDelegate.navigatorKey.currentState!.pop();
      }
      // Reopen immediately, before the asynchronous native hide finishes.
      visibilityChanges.clear();
      auth.logout();
      Future<ByteData?>? response;
      if (useTray) {
        TrayInitializer(container).onTrayIconMouseDown();
      } else {
        response = messenger.handlePlatformMessage(
          managerActivationChannel.name,
          managerActivationChannel.codec.encodeMethodCall(
            const MethodCall('restore'),
          ),
          null,
        );
      }
      await tester.pumpAndSettle();

      expect(await result, isNull);
      if (response != null) {
        expect(
          managerActivationChannel.codec.decodeEnvelope((await response)!),
          isNull,
        );
      }
      expect(visibilityChanges, ['hide', 'show']);
      expect(container.read(authStateProvider).isAdmin, isTrue);
      expect(container.read(adminUnlockedProvider), isFalse);
      expect(find.text('Private admin dialog'), findsNothing);
      expect(find.byType(AdminLockScreen), findsOneWidget);
      expect(find.text('מספרים סידוריים של התקנים'), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
    });
  }
}
