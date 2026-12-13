import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:kol_hashiurim/core/app_mode.dart';
import 'package:kol_hashiurim/core/database/database.dart';
import 'package:kol_hashiurim/models/app_user.dart';
import 'package:kol_hashiurim/services/device_service.dart';
import 'package:kol_hashiurim/services/file_service.dart';
import 'package:kol_hashiurim/services/log_service.dart';
import 'package:kol_hashiurim/services/uploader_sign_in.dart';
import 'package:kol_hashiurim/models/device_info.dart';
import 'package:kol_hashiurim/tray/manager_dialogs.dart';
import 'package:kol_hashiurim/tray/window_actions.dart';

final databaseProvider = Provider<AppDatabase>((_) => AppDatabase());

final logServiceProvider = Provider<LogService>((_) => LogService());

final deviceServiceProvider = Provider<DeviceService>((ref) {
  final logService = ref.watch(logServiceProvider);
  final deviceService = DeviceService(logService);
  ref.onDispose(() => deviceService.dispose());
  return deviceService;
});

final fileServiceProvider = Provider<FileService>((ref) {
  final logService = ref.watch(logServiceProvider);
  return FileService(logService);
});

final connectedDevicesProvider = StreamProvider<List<ConnectedDeviceInfo>>((
  ref,
) {
  return ref.watch(deviceServiceProvider).watchConnectedDevices();
});

final authStateProvider =
    StateNotifierProvider<AuthStateNotifier, AppUserState>((ref) {
      // Only the uploader program watches the devices (to log out when the
      // device is unplugged). The manager program no longer opens the upload
      // screen by itself when a device is plugged in.
      final isUploader = ref.read(appModeProvider) == AppMode.uploader;
      return AuthStateNotifier(ref, enableDevicePolling: isUploader);
    });

class AuthStateNotifier extends StateNotifier<AppUserState> {
  final Ref _ref;
  late final LogService _logService;
  late final DeviceService _deviceService;
  bool _signingIn = false;

  AuthStateNotifier(this._ref, {bool enableDevicePolling = true})
    : super(const AppUserState.loggedOut()) {
    _logService = _ref.read(logServiceProvider);
    _deviceService = _ref.read(deviceServiceProvider);
    if (enableDevicePolling) {
      _listenForDevices();

      _deviceService.startPolling();
      _logService.logInfo('Application started, device polling initiated.');
    }
  }

  void _listenForDevices() {
    _ref.listen<AsyncValue<List<ConnectedDeviceInfo>>>(
      connectedDevicesProvider,
      (_, asyncValue) {
        asyncValue.when(
          data: (List<ConnectedDeviceInfo> devices) {
            state.mapOrNull(
              user: (session) {
                final serial =
                    session.sourceSerial ?? session.device?.serialNumber;
                final mountPath = session.mountPath;
                if (serial == null || mountPath == null) {
                  return;
                }
                // Match the physical device by serial. A changed drive
                // letter (remount, other USB sticks) updates the session
                // path instead of logging the user out (#20).
                ConnectedDeviceInfo? match;
                for (final d in devices) {
                  if (d.serialNumber == serial) {
                    match = d;
                    break;
                  }
                }
                if (match != null) {
                  if (match.mountPath != mountPath) {
                    _logService.logInfo(
                      'Device $serial moved from $mountPath to ${match.mountPath}; updating session.',
                    );
                    state = session.copyWith(mountPath: match.mountPath);
                  }
                  return;
                }

                if (session.device != null) {
                  logout();
                } else {
                  state = session.copyWith(mountPath: null, sourceSerial: null);
                }
              },
            );
          },
          loading: () {},
          error: (err, st) {
            _logService.logError('Error in device stream', err, st);
          },
        );
      },
    );
  }

  /// Opens the upload screen for the first connected device that belongs to a
  /// user. Returns true if a user was logged in.
  Future<bool> _loginIfAuthorizedDevice(
    List<ConnectedDeviceInfo> devices,
  ) async {
    final db = _ref.read(databaseProvider);
    for (final dev in devices) {
      final signIn = await db.findDeviceOnlySignIn(dev.serialNumber);
      if (!mounted || !state.isLoggedOut) return false;
      if (signIn != null) {
        state = AppUserState.user(
          user: signIn.user,
          device: signIn.device,
          mountPath: dev.mountPath,
          sourceSerial: dev.serialNumber,
        );

        _logService.logUserActivity(
          'User ${signIn.user.name} logged in via device ${dev.serialNumber}.',
        );
        await WindowActions.showUserPanel();
        return true;
      }
    }
    return false;
  }

  /// Manual way back to the upload screen (tray menu): scans the connected
  /// devices right now and opens the upload screen for an authorized one, so
  /// returning does not depend on re-plugging the device.
  Future<bool> openUploadScreenForConnectedDevice() async {
    // Only the uploader program has an upload screen. The manager has no
    // unplug logout and must not enter kiosk mode.
    if (_ref.read(appModeProvider) != AppMode.uploader) return false;
    if (state.isUser) return true;
    if (!state.isLoggedOut || _signingIn) return false;
    _signingIn = true;
    try {
      final devices = await _deviceService.getConnectedDevices();
      if (!mounted || !state.isLoggedOut) return false;
      return await _loginIfAuthorizedDevice(devices);
    } finally {
      _signingIn = false;
    }
  }

  Future<PasswordSignInStatus> signInWithPassword(
    String username,
    String password,
  ) async {
    if (!state.isLoggedOut ||
        _signingIn ||
        _ref.read(appModeProvider) != AppMode.uploader) {
      return PasswordSignInStatus.invalidCredentials;
    }
    _signingIn = true;
    try {
      final result = await authenticateUploader(
        database: _ref.read(databaseProvider),
        username: username,
        password: password,
        scanDevices: _deviceService.getConnectedDevices,
        scanFailed: () => _deviceService.lastScanFailed,
      );
      if (!mounted || !state.isLoggedOut) {
        return PasswordSignInStatus.invalidCredentials;
      }
      final session = result.session;
      if (session != null) {
        state = session;
        await WindowActions.showUserPanel();
      }
      return result.status;
    } finally {
      _signingIn = false;
    }
  }

  Future<bool> selectRemovableSource(ConnectedDeviceInfo source) async {
    final session = state.mapOrNull(user: (session) => session);
    if (session == null || session.device != null) return false;
    final devices = await _deviceService.getConnectedDevices();
    if (!mounted ||
        !identical(state, session) ||
        !devices.any(
          (d) =>
              d.serialNumber == source.serialNumber &&
              d.mountPath == source.mountPath,
        )) {
      return false;
    }
    state = session.copyWith(
      mountPath: source.mountPath,
      sourceSerial: source.serialNumber,
    );
    return true;
  }

  Future<void> loginAsAdmin() async {
    _logService.logUserActivity(
      'Admin login requested. Stopping device polling.',
    );
    _deviceService.stopPolling();
    state = const AppUserState.admin();
    await WindowActions.showAdminPanel();
  }

  void logout() {
    _ref.read(adminSessionGenerationProvider.notifier).state++;
    _ref.read(adminUnlockedProvider.notifier).state = false;
    _logService.logUserActivity('User logged out. Resuming device polling.');
    state = const AppUserState.loggedOut();
    if (_ref.read(appModeProvider) == AppMode.uploader) {
      // The uploader program ends on logout, which brings the kiosk back.
      WindowActions.exitUploader();
      return;
    }
    // The manager program does not watch devices, so nothing restarts here.
    final dialogsDismissed = _ref.read(managerDialogsProvider).dismissAll();
    WindowActions.hide(dialogsDismissed: dialogsDismissed);
  }
}

final allUsersProvider = StreamProvider<List<User>>((ref) {
  return ref.watch(databaseProvider).watchAllUsers();
});

final allRabbisProvider = StreamProvider<List<Rabbi>>((ref) {
  return ref.watch(databaseProvider).watchAllRabbis();
});

final allDevicesProvider = StreamProvider<List<DeviceWithUser>>((ref) {
  return ref.watch(databaseProvider).watchAllDevicesWithUser();
});

/// True after the admin entered the manager password in this session.
/// Irrelevant while no admin password is set in the app settings.
final adminUnlockedProvider = StateProvider<bool>((ref) => false);

/// Invalidates a password check that started before the window logged out.
final adminSessionGenerationProvider = StateProvider<int>((ref) => 0);

final appSettingsProvider = StreamProvider<AppSetting>((ref) {
  return ref.watch(databaseProvider).watchAppSettings();
});
