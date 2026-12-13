import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:kol_hashiurim/core/app_mode.dart';
import 'package:kol_hashiurim/core/providers/providers.dart';
import 'package:kol_hashiurim/features/uploader/scan_screen.dart';
import 'package:kol_hashiurim/features/uploader/wizard/upload_wizard_screen.dart';
import 'package:kol_hashiurim/features/admin_panel/screens/admin_panel_screen.dart';
import 'package:kol_hashiurim/features/user_panel/screens/user_transfer_screen.dart';
import 'package:kol_hashiurim/features/waiting_room/waiting_room_providers.dart';
import 'package:kol_hashiurim/features/waiting_room/waiting_room_review_screen.dart';
import 'package:kol_hashiurim/tray/manager_dialogs.dart';

final routerProvider = Provider<GoRouter>((ref) {
  final refreshListenable = ValueNotifier<int>(0);
  ref.onDispose(refreshListenable.dispose);

  ref.listen(authStateProvider, (_, __) => refreshListenable.value++);

  final isUploader = ref.read(appModeProvider) == AppMode.uploader;
  final sender = ref.read(waitingRoomSenderBuilderProvider);

  return GoRouter(
    observers: isUploader ? [] : [ref.read(managerDialogsProvider)],
    initialLocation: isUploader ? '/scan' : '/admin',
    refreshListenable: refreshListenable,
    routes: [
      GoRoute(
        path: '/user',
        builder: (context, state) => isUploader
            ? const UploaderSessionScreen()
            : const UserTransferScreen(),
      ),
      GoRoute(path: '/scan', builder: (context, state) => const ScanScreen()),
      GoRoute(
        path: '/admin',
        builder: (context, state) => const AdminPanelScreen(),
      ),
      if (isUploader) ...[
        GoRoute(
          path: waitingRoomReviewPath,
          builder: (context, state) => const WaitingRoomReviewerGate(),
        ),
        if (sender != null)
          GoRoute(
            path: waitingRoomSubmitPath,
            redirect: (context, state) async =>
                (await ref.read(waitingRoomRepositoryProvider).getSettings())
                    .enabled
                ? null
                : '/scan',
            builder: (context, state) => sender(context),
          ),
      ],
    ],
    redirect: (context, state) {
      final authState = ref.read(authStateProvider);
      final currentLocation = state.uri.path;

      if (isUploader) {
        if (authState.isUser) {
          return currentLocation == '/user' ? null : '/user';
        }
        if (currentLocation == waitingRoomReviewPath ||
            (sender != null && currentLocation == waitingRoomSubmitPath)) {
          return null;
        }
        return currentLocation == '/scan' ? null : '/scan';
      }

      if (authState.isLoggedOut && currentLocation != '/admin') {
        return '/admin';
      }

      if (authState.isAdmin && currentLocation != '/admin') {
        return '/admin';
      }

      if (authState.isUser && currentLocation != '/user') {
        return '/user';
      }

      return null;
    },
  );
});
