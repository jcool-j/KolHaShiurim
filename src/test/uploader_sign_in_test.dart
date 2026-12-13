import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kol_hashiurim/core/app_mode.dart';
import 'package:kol_hashiurim/core/database/database.dart';
import 'package:kol_hashiurim/core/providers/providers.dart';
import 'package:kol_hashiurim/core/router/router.dart';
import 'package:kol_hashiurim/features/uploader/scan_screen.dart';
import 'package:kol_hashiurim/features/uploader/wizard/upload_wizard_screen.dart';
import 'package:kol_hashiurim/features/waiting_room/waiting_room_providers.dart';
import 'package:kol_hashiurim/models/app_user.dart';
import 'package:kol_hashiurim/models/device_info.dart';
import 'package:kol_hashiurim/services/password_verifier.dart';
import 'package:kol_hashiurim/services/uploader_sign_in.dart';

import 'helpers/test_log_service.dart';

class _PasswordSession extends AuthStateNotifier {
  _PasswordSession(super.ref, User user) : super(enableDevicePolling: false) {
    state = AppUserState.user(user: user);
  }
}

// Let the widget test wait for the real database lookup and password check.
class _ObservedSignIn extends AuthStateNotifier {
  _ObservedSignIn(super.ref) : super(enableDevicePolling: false);

  late Future<PasswordSignInStatus> attempt;

  @override
  Future<PasswordSignInStatus> signInWithPassword(
    String username,
    String password,
  ) => attempt = super.signInWithPassword(username, password);
}

void main() {
  const password = 'סיסמת בדיקה ארוכה 123';
  late String verifier;
  late AppDatabase database;
  late int userId;

  setUpAll(() async => verifier = await createPasswordVerifier(password));

  setUp(() async {
    database = AppDatabase.forTesting(NativeDatabase.memory());
    userId = await database.insertUser(UsersCompanion.insert(name: 'Uploader'));
  });

  tearDown(() => database.close());

  testWidgets(
    'password-only session enters the wizard and prompts for a drive',
    (tester) async {
      final user = (await tester.runAsync(
        () => database.getAllUsers(),
      ))!.single;
      final container = ProviderContainer(
        overrides: [
          appModeProvider.overrideWithValue(AppMode.uploader),
          databaseProvider.overrideWithValue(database),
          logServiceProvider.overrideWithValue(TestLogService()),
          connectedDevicesProvider.overrideWith(
            (ref) => Stream.value([
              ConnectedDeviceInfo(mountPath: 'E:/', serialNumber: 'RECORDER'),
            ]),
          ),
          authStateProvider.overrideWith((ref) => _PasswordSession(ref, user)),
        ],
      );
      addTearDown(container.dispose);
      final router = container.read(routerProvider);
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp.router(routerConfig: router),
        ),
      );
      await tester.pumpAndSettle();
      expect(router.routeInformationProvider.value.uri.path, '/user');
      expect(find.byType(UploadWizardScreen), findsOneWidget);
      expect(find.text('בחר התקן להעלאת שיעורים'), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  Future<void> setSignIn(SignInMethod method, {bool disabled = false}) =>
      database.saveUserSignInSettings(
        userId: userId,
        method: method,
        disabled: disabled,
        username: ' recorder ',
        passwordVerifier: verifier,
      );

  test(
    'password verifiers use distinct salts and reject invalid input',
    () async {
      expect(await createPasswordVerifier(password), isNot(verifier));
      expect(verifier, isNot(contains(password)));
      expect(await matchesPasswordVerifier(password, verifier), isTrue);
      expect(await matchesPasswordVerifier('wrong', verifier), isFalse);
      expect(
        await matchesPasswordVerifier(password, 'argon2id-v1:?:?'),
        isFalse,
      );
    },
  );

  test(
    'password-only sign-in works without a device and respects suspension',
    () async {
      await setSignIn(SignInMethod.passwordOnly);
      Future<PasswordSignInResult> signIn(
        String username,
        String suppliedPassword,
      ) => authenticateUploader(
        database: database,
        username: username,
        password: suppliedPassword,
        scanDevices: () async => throw StateError('Unexpected scan'),
      );

      final result = await signIn(' RECORDER ', password);
      expect(result.status, PasswordSignInStatus.signedIn);
      expect(
        result.session!.mapOrNull(user: (session) => session.user.id),
        userId,
      );
      expect(
        result.session!.mapOrNull(user: (session) => session.device),
        isNull,
      );
      expect(
        (await signIn('recorder', 'wrong')).status,
        PasswordSignInStatus.invalidCredentials,
      );
      expect(
        (await signIn('unknown', password)).status,
        PasswordSignInStatus.invalidCredentials,
      );

      await setSignIn(SignInMethod.passwordOnly, disabled: true);
      expect(
        (await signIn('recorder', password)).status,
        PasswordSignInStatus.invalidCredentials,
      );
    },
  );

  testWidgets('failed uploader sign-ins share the same suspension guidance', (
    tester,
  ) async {
    final container = ProviderContainer(
      overrides: [
        appModeProvider.overrideWithValue(AppMode.uploader),
        databaseProvider.overrideWithValue(database),
        logServiceProvider.overrideWithValue(TestLogService()),
        authStateProvider.overrideWith(_ObservedSignIn.new),
        waitingRoomAvailabilityProvider.overrideWith(
          (_) => Stream.value((enabled: false, reviewerEnabled: false)),
        ),
      ],
    );
    addTearDown(container.dispose);
    final auth = container.read(authStateProvider.notifier) as _ObservedSignIn;
    await tester.runAsync(() => setSignIn(SignInMethod.passwordOnly));
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const MaterialApp(
          home: Directionality(
            textDirection: TextDirection.rtl,
            child: ScanScreen(),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    Future<void> expectGenericFailure(String username, String candidate) async {
      await tester.enterText(find.byType(TextFormField).at(0), username);
      await tester.enterText(find.byType(TextFormField).at(1), candidate);
      final status = await tester.runAsync(() async {
        await tester.tap(find.text('התחבר עם שם משתמש וסיסמה'));
        return auth.attempt;
      });
      await tester.pumpAndSettle();
      expect(status, PasswordSignInStatus.invalidCredentials);
      expect(container.read(authStateProvider).isLoggedOut, isTrue);
      expect(
        find.text(
          'לא ניתן להתחבר. בדוק את שם המשתמש והסיסמה. '
          'אם הפרטים נכונים, ייתכן שהחשבון הושהה. פנה למנהל המערכת.',
        ),
        findsOneWidget,
      );
    }

    await expectGenericFailure('recorder', 'wrong');
    await expectGenericFailure('unknown', password);
    await tester.runAsync(
      () => setSignIn(SignInMethod.passwordOnly, disabled: true),
    );
    await expectGenericFailure('recorder', password);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  test(
    'combined sign-in needs a connected, enabled device assigned to the account',
    () async {
      await setSignIn(SignInMethod.passwordAndDevice);
      final otherId = await database.insertUser(
        UsersCompanion.insert(name: 'Other user'),
      );
      await database.insertDevice(
        DevicesCompanion.insert(
          userId: otherId,
          serialNumber: 'OTHER',
          sourcePath: 'recordings',
        ),
      );
      final deviceId = await database.insertDevice(
        DevicesCompanion.insert(
          userId: userId,
          serialNumber: 'MINE',
          sourcePath: 'recordings',
        ),
      );
      final other = ConnectedDeviceInfo(
        mountPath: 'F:/',
        serialNumber: 'OTHER',
      );
      final mine = ConnectedDeviceInfo(mountPath: 'G:/', serialNumber: 'MINE');

      Future<PasswordSignInResult> signIn(List<ConnectedDeviceInfo> drives) =>
          authenticateUploader(
            database: database,
            username: 'recorder',
            password: password,
            scanDevices: () async => drives,
          );

      expect(await database.findDeviceOnlySignIn('MINE'), isNull);
      expect(
        (await signIn([other])).status,
        PasswordSignInStatus.registeredDeviceRequired,
      );
      final result = await signIn([other, mine]);
      expect(result.status, PasswordSignInStatus.signedIn);
      expect(
        result.session!.mapOrNull(user: (session) => session.device?.id),
        deviceId,
      );
      expect(
        result.session!.mapOrNull(user: (session) => session.mountPath),
        'G:/',
      );

      await (database.update(database.devices)
            ..where((device) => device.id.equals(deviceId)))
          .write(const DevicesCompanion(isDisabled: Value(true)));
      expect(
        (await signIn([mine])).status,
        PasswordSignInStatus.registeredDeviceRequired,
      );
    },
  );

  test(
    'settings keep the previous password when only the sign-in name changes',
    () async {
      await setSignIn(SignInMethod.passwordOnly);
      await database.saveUserSignInSettings(
        userId: userId,
        method: SignInMethod.passwordAndDevice,
        disabled: false,
        username: 'new-recorder',
      );
      expect(await database.findPasswordAccount('recorder'), isNull);
      final account = await database.findPasswordAccount('new-recorder');
      expect(account?.credentials.passwordVerifier, verifier);
      expect(account?.user.signInMethod, SignInMethod.passwordAndDevice);
    },
  );

  test('switching to device-only frees the username', () async {
    await setSignIn(SignInMethod.passwordOnly);
    await database.saveUserSignInSettings(
      userId: userId,
      method: SignInMethod.deviceOnly,
      disabled: false,
      username: 'recorder',
    );
    expect(await database.findPasswordAccount('recorder'), isNull);
    expect(await database.getUserCredentials(userId), isNull);
  });

  test('duplicate serial rows do not throw', () async {
    for (var i = 0; i < 2; i++) {
      await database.insertDevice(
        DevicesCompanion.insert(
          serialNumber: i == 0 ? 'ABCD-1234' : 'abcd1234',
          userId: userId,
          sourcePath: 'E:\\',
        ),
      );
    }
    final device = await database.getDeviceBySerial('ABCD-1234');
    expect(device, isNotNull);
  });
}
