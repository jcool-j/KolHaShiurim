import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kol_hashiurim/core/database/database.dart';

void main() {
  late AppDatabase database;

  setUp(() {
    database = AppDatabase.forTesting(NativeDatabase.memory());
  });

  tearDown(() => database.close());

  test('device-only sign-in requires an enabled user and device', () async {
    final userId = await database.insertUser(
      UsersCompanion.insert(name: 'Uploader'),
    );
    final deviceId = await database.insertDevice(
      DevicesCompanion.insert(
        userId: userId,
        serialNumber: 'RECORDER',
        sourcePath: 'recordings',
      ),
    );

    expect((await database.findDeviceOnlySignIn('RECORDER'))?.user.id, userId);
    await (database.update(database.devices)
          ..where((d) => d.id.equals(deviceId)))
        .write(const DevicesCompanion(isDisabled: Value(true)));
    expect(await database.findDeviceOnlySignIn('RECORDER'), isNull);
    await (database.update(database.devices)
          ..where((d) => d.id.equals(deviceId)))
        .write(const DevicesCompanion(isDisabled: Value(false)));

    final user = database.update(database.users)
      ..where((u) => u.id.equals(userId));
    await user.write(const UsersCompanion(isDisabled: Value(true)));
    expect(await database.findDeviceOnlySignIn('RECORDER'), isNull);
    await user.write(
      const UsersCompanion(
        isDisabled: Value(false),
        signInMethod: Value(SignInMethod.passwordAndDevice),
      ),
    );
    expect(await database.findDeviceOnlySignIn('RECORDER'), isNull);
    await user.write(
      const UsersCompanion(signInMethod: Value(SignInMethod.passwordOnly)),
    );
    expect(await database.findDeviceOnlySignIn('RECORDER'), isNull);
  });

  test('credential lookups respect mode and suspension', () async {
    final userId = await database.insertUser(
      UsersCompanion.insert(name: 'Uploader'),
    );
    await database.setUserCredentials(
      userId: userId,
      username: '  Recorder  ',
      passwordVerifier: 'encoded-verifier',
    );
    expect(await database.findCredentialsForSignIn('RECORDER'), isNull);

    final user = database.update(database.users)
      ..where((u) => u.id.equals(userId));
    await user.write(
      const UsersCompanion(signInMethod: Value(SignInMethod.passwordOnly)),
    );
    expect(
      (await database.findCredentialsForSignIn(' RECORDER '))?.passwordVerifier,
      'encoded-verifier',
    );

    final secondId = await database.insertUser(
      UsersCompanion.insert(name: 'Second uploader'),
    );
    await expectLater(
      database.setUserCredentials(
        userId: secondId,
        username: 'recorder',
        passwordVerifier: 'another-verifier',
      ),
      throwsException,
    );
    expect(
      (await database.findCredentialsForSignIn('recorder'))?.userId,
      userId,
    );

    await user.write(
      const UsersCompanion(signInMethod: Value(SignInMethod.passwordAndDevice)),
    );
    expect(await database.findCredentialsForSignIn('recorder'), isNotNull);
    await user.write(const UsersCompanion(isDisabled: Value(true)));
    expect(await database.findCredentialsForSignIn('recorder'), isNull);
    await database.deleteUser(userId);
    expect(await database.select(database.userCredentials).get(), isEmpty);
  });

  test(
    'target grants preserve management access during legacy edits',
    () async {
      final userId = await database.insertUser(
        UsersCompanion.insert(name: 'Uploader'),
      );
      final rabbiId = await database.insertRabbi(
        RabbisCompanion.insert(name: 'Rabbi', targetPath: r'D:\lessons'),
      );

      await database.setPermissionsForUser(userId, {
        rabbiId: ['daily'],
      });
      expect(
        (await database.watchPermissionsForUser(userId).first)
            .single
            .canManageFiles,
        isFalse,
      );
      await database.setPermissionsForUser(
        userId,
        {
          rabbiId: ['daily'],
        },
        manageFilesByRabbi: {rabbiId: true},
      );
      await database.setPermissionsForUser(userId, {
        rabbiId: ['daily', 'weekly'],
      });
      final updated =
          (await database.watchPermissionsForUser(userId).first).single;
      expect(updated.specificPaths, ['daily', 'weekly']);
      expect(updated.canManageFiles, isTrue);

      await database.setPermissionsForUser(
        userId,
        {
          rabbiId: ['weekly'],
        },
        manageFilesByRabbi: {rabbiId: false},
      );
      expect(
        (await database.watchPermissionsForUser(userId).first)
            .single
            .canManageFiles,
        isFalse,
      );
      await (database.update(database.users)..where((u) => u.id.equals(userId)))
          .write(const UsersCompanion(isDisabled: Value(true)));
      expect(await database.watchPermissionsForUser(userId).first, isEmpty);
      expect(await database.currentUploadPermissions(userId), isEmpty);
      expect(await database.getPermissionsForUser(userId), hasLength(1));
    },
  );

  test('deleting a user also removes the serial number sign-in (#50)', () async {
    final userId = await database.insertUser(
      UsersCompanion.insert(name: 'Recorder'),
    );
    await database.insertDevice(
      DevicesCompanion.insert(
        userId: userId,
        serialNumber: 'GONE-0001',
        sourcePath: 'recordings',
      ),
    );
    expect(await database.findDeviceOnlySignIn('GONE-0001'), isNotNull);
    await database.deleteUser(userId);
    expect(await database.findDeviceOnlySignIn('GONE-0001'), isNull);
    expect(await database.select(database.devices).get(), isEmpty);
  });
}
