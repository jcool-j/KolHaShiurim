import 'dart:convert';
import 'dart:io';
import 'package:drift/drift.dart';
import 'package:drift/native.dart';
import 'package:path_provider/path_provider.dart';
import 'package:path/path.dart' as p;
import 'package:kol_hashiurim/utils/safe_subfolder.dart';

import 'database_paths.dart';
part 'tables.dart';
part 'database.g.dart';

/// Normalizes a device serial number to the scanner's uppercase
/// `XXXX-XXXX` format so a manually typed serial matches a scanned
/// device (#18).
String normalizeSerialNumber(String serial) {
  final cleaned = serial.trim().replaceAll('-', '').toUpperCase();
  if (cleaned.length == 8) {
    return '${cleaned.substring(0, 4)}-${cleaned.substring(4)}';
  }
  return cleaned;
}

/// Matches a stored serial against both the exact text and its normalized
/// form, so legacy or non-standard serials keep working (#18).
Expression<bool> _serialMatches(GeneratedColumn<String> column, String serial) {
  final trimmed = serial.trim();
  final normalized = normalizeSerialNumber(trimmed);
  if (normalized == trimmed) {
    return column.equals(trimmed);
  }
  return column.equals(trimmed) | column.equals(normalized);
}

@DriftDatabase(
  tables: [
    Users,
    UserCredentials,
    Devices,
    Rabbis,
    UserRabbiPermissions,
    Transfers,
    AppSettings,
    WaitingRoomRequests,
    WaitingRoomSettings,
  ],
)
class AppDatabase extends _$AppDatabase {
  AppDatabase() : super(_openConnection());
  AppDatabase.forDirectory(Directory directory)
    : super(_openConnection(directory));
  AppDatabase.forTesting(super.executor);

  @override
  int get schemaVersion => 10;

  @override
  MigrationStrategy get migration {
    return MigrationStrategy(
      onCreate: (Migrator m) async {
        await m.createAll();
      },
      onUpgrade: (Migrator m, int from, int to) => transaction(() async {
        if (from < 2) {
          await m.createTable(appSettings);
        }
        if (from < 3) {
          await m.addColumn(
            userRabbiPermissions,
            userRabbiPermissions.specificPath,
          );
        }
        if (from < 4) {
          await m.addColumn(users, users.additionalInfo);
        }
        if (from < 6) {
          await m.alterTable(
            TableMigration(
              devices,
              newColumns: [devices.isDisabled, devices.restrictSourcePath],
            ),
          );
        } else if (from < 7) {
          await m.addColumn(devices, devices.isDisabled);
          await m.addColumn(devices, devices.restrictSourcePath);
        }
        if (from < 7) {
          await m.addColumn(users, users.signInMethod);
          await m.addColumn(users, users.isDisabled);
          await m.addColumn(
            userRabbiPermissions,
            userRabbiPermissions.canManageFiles,
          );
          await m.createTable(userCredentials);
        }
        if (from < 8) {
          await m.createTable(waitingRoomRequests);
          await m.createTable(waitingRoomSettings);
        }
        if (from < 9) {
          await m.addColumn(appSettings, appSettings.allowDocuments);
        }
        if (from < 10) {
          await m.addColumn(appSettings, appSettings.adminPasswordVerifier);
        }
      }),
    );
  }

  Future<List<User>> getAllUsers() => select(users).get();
  Stream<List<User>> watchAllUsers() => select(users).watch();

  Future<UserCredential?> getUserCredentials(int userId) => (select(
    userCredentials,
  )..where((c) => c.userId.equals(userId))).getSingleOrNull();

  Future<int> insertUser(UsersCompanion user) => into(users).insert(user);
  Future<bool> updateUser(UsersCompanion user) => update(users).replace(user);
  Future<int> deleteUser(int id) => transaction(() async {
    await (delete(userCredentials)..where((c) => c.userId.equals(id))).go();
    await (delete(devices)..where((d) => d.userId.equals(id))).go();
    await (delete(
      userRabbiPermissions,
    )..where((p) => p.userId.equals(id))).go();
    await (delete(transfers)..where((t) => t.userId.equals(id))).go();
    return (delete(users)..where((u) => u.id.equals(id))).go();
  });

  /// Stores the encoded password verifier produced by the sign-in service.
  Future<void> setUserCredentials({
    required int userId,
    required String username,
    required String passwordVerifier,
  }) async {
    final normalizedUsername = username.trim().toLowerCase();
    if (normalizedUsername.isEmpty || passwordVerifier.trim().isEmpty) {
      throw ArgumentError('A username and password verifier are required.');
    }

    await transaction(() async {
      final user = await (select(
        users,
      )..where((u) => u.id.equals(userId))).getSingleOrNull();
      if (user == null) {
        throw StateError('Cannot set credentials for an unknown user.');
      }
      await into(userCredentials).insertOnConflictUpdate(
        UserCredentialsCompanion(
          userId: Value(userId),
          username: Value(normalizedUsername),
          passwordVerifier: Value(passwordVerifier),
        ),
      );
    });
  }

  Future<void> saveUserSignInSettings({
    required int userId,
    required SignInMethod method,
    required bool disabled,
    required String username,
    String? passwordVerifier,
  }) => transaction(() async {
    if (method == SignInMethod.deviceOnly) {
      // Device-only users have no username, so the name is free again.
      await (delete(
        userCredentials,
      )..where((c) => c.userId.equals(userId))).go();
    } else {
      final verifier =
          passwordVerifier ??
          (await getUserCredentials(userId))?.passwordVerifier;
      if (verifier == null) throw StateError('A password must be configured.');
      await setUserCredentials(
        userId: userId,
        username: username,
        passwordVerifier: verifier,
      );
    }
    final updated = await (update(users)..where((u) => u.id.equals(userId)))
        .write(
          UsersCompanion(
            signInMethod: Value(method),
            isDisabled: Value(disabled),
          ),
        );
    if (updated != 1) throw StateError('The user no longer exists.');
  });

  /// Looks up a verifier eligible for password sign-in. The caller still
  /// verifies the password and, when required, the user's registered device.
  Future<UserCredential?> findCredentialsForSignIn(String username) async =>
      (await findPasswordAccount(username))?.credentials;

  Future<({User user, UserCredential credentials})?> findPasswordAccount(
    String username,
  ) async {
    final query =
        select(userCredentials).join([
          innerJoin(users, users.id.equalsExp(userCredentials.userId)),
        ])..where(
          userCredentials.username.equals(username.trim().toLowerCase()) &
              users.isDisabled.equals(false) &
              (users.signInMethod.equalsValue(SignInMethod.passwordOnly) |
                  users.signInMethod.equalsValue(
                    SignInMethod.passwordAndDevice,
                  )),
        );
    query
      ..orderBy([OrderingTerm.asc(userCredentials.userId)])
      ..limit(1);
    final row = await query.getSingleOrNull();
    if (row == null) return null;
    return (
      user: row.readTable(users),
      credentials: row.readTable(userCredentials),
    );
  }

  Stream<List<Device>> watchAllDevices() => select(devices).watch();

  Stream<List<DeviceWithUser>> watchAllDevicesWithUser() {
    final query = select(
      devices,
    ).join([innerJoin(users, users.id.equalsExp(devices.userId))]);
    return query.watch().map((rows) {
      return rows.map((row) {
        return DeviceWithUser(
          device: row.readTable(devices),
          user: row.readTable(users),
        );
      }).toList();
    });
  }

  /// First device with this serial. Duplicate or legacy rows must not throw.
  Future<Device?> getDeviceBySerial(String serial) =>
      (select(devices)
            ..where((d) => _serialMatches(d.serialNumber, serial))
            ..orderBy([(d) => OrderingTerm.asc(d.id)])
            ..limit(1))
          .getSingleOrNull();

  Future<DeviceWithUser?> findDeviceOnlySignIn(String serial) async {
    final query =
        select(
          devices,
        ).join([innerJoin(users, users.id.equalsExp(devices.userId))])..where(
          _serialMatches(devices.serialNumber, serial) &
              devices.isDisabled.equals(false) &
              users.isDisabled.equals(false) &
              users.signInMethod.equalsValue(SignInMethod.deviceOnly),
        );
    query
      ..orderBy([OrderingTerm.asc(devices.id)])
      ..limit(1);
    final row = await query.getSingleOrNull();
    if (row == null) return null;
    return DeviceWithUser(
      device: row.readTable(devices),
      user: row.readTable(users),
    );
  }

  Future<int> insertDevice(DevicesCompanion device) =>
      into(devices).insert(device);
  Future<bool> updateDevice(DevicesCompanion device) =>
      update(devices).replace(device);
  Future<int> deleteDevice(int id) =>
      (delete(devices)..where((d) => d.id.equals(id))).go();

  Stream<List<Rabbi>> watchAllRabbis() => select(rabbis).watch();
  Future<int> insertRabbi(RabbisCompanion rabbi) => into(rabbis).insert(rabbi);
  Future<bool> updateRabbi(RabbisCompanion rabbi) =>
      update(rabbis).replace(rabbi);
  Future<int> deleteRabbi(int id) => transaction(() async {
    await (delete(
      userRabbiPermissions,
    )..where((p) => p.rabbiId.equals(id))).go();
    return (delete(rabbis)..where((r) => r.id.equals(id))).go();
  });

  JoinedSelectStatement _uploadPermissionsQuery(int userId) =>
      select(userRabbiPermissions).join([
        innerJoin(rabbis, rabbis.id.equalsExp(userRabbiPermissions.rabbiId)),
        innerJoin(users, users.id.equalsExp(userRabbiPermissions.userId)),
      ])..where(users.id.equals(userId) & users.isDisabled.equals(false));

  Stream<List<UserPermissionInfo>> watchPermissionsForUser(int userId) =>
      _uploadPermissionsQuery(userId).watch().map(_readUploadPermissions);

  Future<List<UserPermissionInfo>> currentUploadPermissions(int userId) async =>
      _readUploadPermissions(await _uploadPermissionsQuery(userId).get());

  List<UserPermissionInfo> _readUploadPermissions(List<TypedResult> rows) =>
      rows.map((row) {
        final p = row.readTable(userRabbiPermissions);
        final rawPathData = p.specificPath;
        List<String?> paths = [];
        if (rawPathData != null && rawPathData.isNotEmpty) {
          try {
            final decoded = json.decode(rawPathData) as List;
            paths = decoded.map((e) => e as String?).toList();
            if (paths.isEmpty) {
              paths.add(null);
            }
          } catch (e) {
            paths.add(rawPathData);
          }
        } else {
          paths.add(null);
        }
        return UserPermissionInfo(
          rabbi: row.readTable(rabbis),
          specificPaths: paths,
          canManageFiles: p.canManageFiles,
        );
      }).toList();

  Future<void> setPermissionsForUser(
    int userId,
    Map<int, List<String?>> permissions, {
    Map<int, bool> manageFilesByRabbi = const {},
  }) async {
    await transaction(() async {
      final previousAccess = {
        for (final grant in await getPermissionsForUser(userId))
          grant.rabbiId: grant.canManageFiles,
      };
      await (delete(
        userRabbiPermissions,
      )..where((p) => p.userId.equals(userId))).go();

      for (final entry in permissions.entries) {
        final rabbiId = entry.key;
        final paths = entry.value;
        final cleanPaths = <String>[];
        for (final raw in paths) {
          if (raw == null || raw.trim().isEmpty) continue;
          final cleaned = cleanSubfolder(raw);
          if (cleaned == null) {
            throw ArgumentError('Invalid subfolder: $raw');
          }
          if (cleaned.isNotEmpty) cleanPaths.add(cleaned);
        }
        final specificPathJson = json.encode(cleanPaths);
        await into(userRabbiPermissions).insert(
          UserRabbiPermissionsCompanion.insert(
            userId: userId,
            rabbiId: rabbiId,
            specificPath: Value(specificPathJson),
            canManageFiles: Value(
              manageFilesByRabbi[rabbiId] ?? previousAccess[rabbiId] ?? false,
            ),
          ),
        );
      }
    });
  }

  Future<List<UserRabbiPermission>> getPermissionsForUser(int userId) async {
    final permissions = await (select(
      userRabbiPermissions,
    )..where((p) => p.userId.equals(userId))).get();
    return permissions;
  }

  Future<int> logTransfer(TransfersCompanion transfer) =>
      into(transfers).insert(transfer);

  Future<AppSetting> getAppSettings() async {
    var setting = await (select(
      appSettings,
    )..where((s) => s.id.equals(1))).getSingleOrNull();

    if (setting == null) {
      final defaultSettings = AppSettingsCompanion.insert(id: const Value(1));
      await into(
        appSettings,
      ).insert(defaultSettings, mode: InsertMode.insertOrIgnore);
      setting = await (select(
        appSettings,
      )..where((s) => s.id.equals(1))).getSingle();
    }
    return setting;
  }

  Stream<AppSetting> watchAppSettings() {
    return (select(appSettings)..where((s) => s.id.equals(1))).watchSingle();
  }

  Future<void> updateAppSettings(AppSettingsCompanion settings) {
    return (update(appSettings)..where((s) => s.id.equals(1))).write(settings);
  }
}

class DeviceWithUser {
  final Device device;
  final User user;
  DeviceWithUser({required this.device, required this.user});
}

class UserPermissionInfo {
  final Rabbi rabbi;
  final List<String?> specificPaths;
  final bool canManageFiles;
  UserPermissionInfo({
    required this.rabbi,
    required this.specificPaths,
    this.canManageFiles = false,
  });
}

LazyDatabase _openConnection([Directory? directory]) {
  return LazyDatabase(() async {
    final documents = directory ?? await getApplicationDocumentsDirectory();
    final File file;
    if (directory == null && Platform.isWindows) {
      final localAppData = Platform.environment['LOCALAPPDATA'];
      if (localAppData == null || !p.isAbsolute(localAppData)) {
        throw FileSystemException('Windows LocalAppData is unavailable.');
      }
      file = await resolveWindowsDatabaseFile(
        documents: documents,
        localAppData: Directory(localAppData),
      );
    } else {
      // Keep the existing behavior for other platforms and custom test paths.
      final currentFile = File(p.join(documents.path, databaseName));
      final legacyFile = File(p.join(documents.path, legacyDatabaseName));
      file = !await currentFile.exists() && await legacyFile.exists()
          ? legacyFile
          : currentFile;
    }
    return NativeDatabase(
      file,
      setup: (database) {
        database.execute('PRAGMA journal_mode=WAL;');
        // Two programs share this file; wait for a lock instead of failing.
        database.execute('PRAGMA busy_timeout=5000;');
      },
    );
  });
}
