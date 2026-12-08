import 'package:kol_hashiurim/core/database/database.dart';
import 'package:kol_hashiurim/models/app_user.dart';
import 'package:kol_hashiurim/models/device_info.dart';
import 'package:kol_hashiurim/services/password_verifier.dart';

enum PasswordSignInStatus {
  signedIn,
  invalidCredentials,
  registeredDeviceRequired,
  deviceScanFailed,
}

typedef PasswordSignInResult = ({
  PasswordSignInStatus status,
  AppUserState? session,
});

Future<PasswordSignInResult> authenticateUploader({
  required AppDatabase database,
  required String username,
  required String password,
  required Future<List<ConnectedDeviceInfo>> Function() scanDevices,
  bool Function()? scanFailed,
}) async {
  const invalid = (
    status: PasswordSignInStatus.invalidCredentials,
    session: null,
  );
  if (username.trim().isEmpty ||
      username.length > 128 ||
      password.isEmpty ||
      password.length > 1024) {
    return invalid;
  }

  final account = await database.findPasswordAccount(username);
  if (!await matchesPasswordVerifier(
        password,
        account?.credentials.passwordVerifier,
      ) ||
      account == null) {
    return invalid;
  }

  final connected = account.user.signInMethod == SignInMethod.passwordAndDevice
      ? await scanDevices()
      : const <ConnectedDeviceInfo>[];
  // Password verification can take time. A settings change in another process
  // must take effect before we establish the session.
  final current = await database.findPasswordAccount(username);
  if (current == null ||
      current.credentials != account.credentials ||
      current.user.signInMethod != account.user.signInMethod) {
    return invalid;
  }
  final user = current.user;

  if (user.signInMethod == SignInMethod.passwordOnly) {
    return (
      status: PasswordSignInStatus.signedIn,
      session: AppUserState.user(user: user),
    );
  }

  for (final source in connected) {
    final device = await database.getDeviceBySerial(source.serialNumber);
    if (device != null && device.userId == user.id && !device.isDisabled) {
      return (
        status: PasswordSignInStatus.signedIn,
        session: AppUserState.user(
          user: user,
          device: device,
          mountPath: source.mountPath,
          sourceSerial: source.serialNumber,
        ),
      );
    }
  }
  if (scanFailed?.call() ?? false) {
    return (status: PasswordSignInStatus.deviceScanFailed, session: null);
  }
  return (status: PasswordSignInStatus.registeredDeviceRequired, session: null);
}
