import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;
import 'package:kol_hashiurim/core/database/database.dart';
import 'package:kol_hashiurim/core/providers/providers.dart';
import 'package:kol_hashiurim/models/app_user.dart';

final sourceFilesProvider = FutureProvider.autoDispose<List<File>>((ref) async {
  final authState = ref.watch(authStateProvider);
  final fileService = ref.watch(fileServiceProvider);
  final logService = ref.read(logServiceProvider);
  final includeDocuments =
      ref.watch(appSettingsProvider).valueOrNull?.allowDocuments ?? false;

  ref.watch(lastCopiedFileNameProvider);

  return authState.maybeMap(
    user: (userState) async {
      final mountPath = userState.mountPath;
      if (mountPath == null) return [];
      final root = p.normalize(mountPath);
      // A device with restrictSourcePath=false may browse the whole
      // device; the source path is then only a convenience default (#22).
      final device = userState.device;
      final sourcePath = (device != null && !device.restrictSourcePath)
          ? root
          : p.normalize(p.join(root, device?.sourcePath ?? ''));
      if (!p.equals(root, sourcePath) && !p.isWithin(root, sourcePath)) {
        return [];
      }
      logService.logInfo(
        'Fetching audio files from device source path: $sourcePath for user: ${userState.user.name}',
      );
      try {
        return await fileService.getAudioFiles(
          sourcePath,
          includeDocuments: includeDocuments,
        );
      } catch (e, st) {
        logService.logError(
          'Failed to get audio files from $sourcePath',
          e,
          st,
        );
        return [];
      }
    },
    orElse: () {
      logService.logInfo(
        'No user logged in, returning empty list for source files.',
      );
      return [];
    },
  );
});

final allowedRabbisProvider =
    StreamProvider.autoDispose<List<UserPermissionInfo>>((ref) {
      final authState = ref.watch(authStateProvider);
      final db = ref.watch(databaseProvider);
      final logService = ref.read(logServiceProvider);

      return authState.maybeMap(
        user: (userState) {
          logService.logInfo(
            'Watching permissions for user: ${userState.user.name}',
          );
          return db.watchPermissionsForUser(userState.user.id);
        },
        orElse: () {
          logService.logInfo(
            'No user logged in, returning empty stream for allowed rabbis.',
          );
          return Stream.value([]);
        },
      );
    });

// A restarted Drift watch may initially replay a cached result. Use its
// updates as change notifications, but always read current SQLite grants
// for the management entry, including after a cross-process denial.
final fileManagementPermissionsProvider =
    StreamProvider.autoDispose<List<UserPermissionInfo>>((ref) {
      final session = ref.watch(authStateProvider).mapOrNull(user: (u) => u);
      if (session == null) return Stream.value(const []);
      final db = ref.watch(databaseProvider);
      final userId = session.user.id;
      return db
          .watchPermissionsForUser(userId)
          .asyncMap((_) => db.currentUploadPermissions(userId));
    });

final lastCopiedFileNameProvider = StateProvider<String?>((ref) => null);
