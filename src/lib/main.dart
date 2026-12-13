import 'package:kol_hashiurim/features/waiting_room/waiting_room_providers.dart';
import 'package:kol_hashiurim/features/waiting_room/waiting_room_sender_screen.dart';
import 'package:flutter/material.dart';
import 'package:kol_hashiurim/core/app_mode.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:kol_hashiurim/core/providers/providers.dart';
import 'package:kol_hashiurim/core/router/router.dart';
import 'package:kol_hashiurim/sponsor_banner.dart';
import 'package:kol_hashiurim/tray/admin_elevation.dart';
import 'package:kol_hashiurim/tray/tray_initializer.dart';
import 'package:kol_hashiurim/tray/window_actions.dart';
import 'package:window_manager/window_manager.dart';

void main(List<String> args) async {
  WidgetsFlutterBinding.ensureInitialized();

  // Removed CoInitializeEx call to prevent RPC_E_CHANGED_MODE error.
  // Flutter and window_manager already initialize COM on the main thread.

  final isUploader = args.contains(uploaderArgument);
  final container = ProviderContainer(
    overrides: [
      appModeProvider.overrideWithValue(
        isUploader ? AppMode.uploader : AppMode.manager,
      ),
      waitingRoomSenderBuilderProvider.overrideWithValue(
        (context) => const WaitingRoomSenderScreen(),
      ),
    ],
  );
  final logService = container.read(logServiceProvider);
  await logService.init();
  try {
    FlutterError.onError = (details) {
      FlutterError.presentError(details);
      logService.logError(
        'Flutter framework error.',
        details.exception,
        details.stack,
      );
    };
    final dispatcher = WidgetsBinding.instance.platformDispatcher;
    dispatcher.onError = (error, stack) {
      logService.logError('Unhandled asynchronous error.', error, stack);
      return true;
    };
    await logService.logInfo('Logger initialized in main.');
    await windowManager.ensureInitialized();

    final bool startSilently = args.contains('--silent') || args.contains('-s');
    logService.logInfo('startSilently = $startSilently');
    logService.logInfo('Process args: $args');

    // A distinct title per program, so the window lookup by title in
    // WindowActions never matches the other program's window.
    final windowOptions = WindowOptions(
      size: const Size(1280, 720),
      center: true,
      title: isUploader ? 'קול השיעורים - העלאה' : 'קול השיעורים',
    );

    if (isUploader) {
      // Uploader program: no tray, no hidden start. The window opens on the
      // scan screen, which looks for an authorized device.
      await windowManager.waitUntilReadyToShow(windowOptions, () async {});
    } else {
      await windowManager.waitUntilReadyToShow(windowOptions, () async {
        try {
          if (startSilently) {
            logService.logInfo(
              'Application starting silently: keeping window hidden.',
            );
            // The native manager window is created hidden. Do not hide it
            // here: an ordinary second launch may already have revealed it.
          } else {
            logService.logInfo(
              'Application starting normally: showing window.',
            );
            await windowManager.show();
            await windowManager.focus();
            container.read(authStateProvider.notifier).loginAsAdmin();
          }
        } catch (e, st) {
          logService.logError('Error while handling readyToShow: $e\n$st');
        }
      });
    }

    WindowActions.isUploader = isUploader;
    await WindowActions.init();
    WindowActions.onBeforeExit = () async {
      await logService.logInfo('Application exiting.');
      await logService.flush();
    };
    WindowActions.onWindowCloseCallback = () {
      logService.logUserActivity('Application window closed, logging out.');
      container.read(authStateProvider.notifier).logout();
    };

    if (!isUploader) {
      await TrayInitializer(container).init();
    }

    final router = container.read(routerProvider);
    WindowActions.router = router;
    if (isUploader) {
      await WindowActions.showScanScreen();
    }

    await container.read(databaseProvider).getAppSettings();
    logService.logInfo('App settings loaded.');

    runApp(
      UncontrolledProviderScope(container: container, child: const MyApp()),
    );

    WidgetsBinding.instance.addPostFrameCallback((_) {
      final mode = isUploader ? 'uploader' : 'manager';
      logService.logInfo('Startup ready: $mode');
    });

    if (!isUploader && !startSilently) {
      // Serial changes need administrator rights: ask once, up front.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        askForAdminIfNeeded(router.routerDelegate.navigatorKey.currentContext);
      });
    }
  } catch (error, stack) {
    await logService.logError('Startup failed.', error, stack);
    rethrow;
  }
}

class MyApp extends ConsumerWidget {
  const MyApp({super.key});

  static const Color accentGold = Color(0xFFB89B72);
  static const Color parchmentBackground = Color(0xFFF9F6F2);
  static const Color inkBrownText = Color(0xFF3C3631);
  static const Color darkBackground = Color(0xFF2E2823);
  static const Color darkSurface = Color(0xFF4A433D);

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final router = ref.watch(routerProvider);

    final lightTheme = ThemeData(
      useMaterial3: true,
      brightness: Brightness.light,
      colorScheme: const ColorScheme(
        brightness: Brightness.light,
        primary: accentGold,
        onPrimary: Colors.white,
        secondary: accentGold,
        onSecondary: Colors.white,
        error: Colors.red,
        onError: Colors.white,
        surface: parchmentBackground,
        onSurface: inkBrownText,
      ),
      scaffoldBackgroundColor: parchmentBackground,
      appBarTheme: const AppBarTheme(
        centerTitle: true,
        elevation: 0.5,
        backgroundColor: parchmentBackground,
        foregroundColor: inkBrownText,
        titleTextStyle: TextStyle(
          color: inkBrownText,
          fontSize: 20,
          fontWeight: FontWeight.w600,
        ),
      ),
      textTheme: Theme.of(
        context,
      ).textTheme.apply(bodyColor: inkBrownText, displayColor: inkBrownText),
      elevatedButtonTheme: ElevatedButtonThemeData(
        style: ElevatedButton.styleFrom(
          backgroundColor: accentGold,
          foregroundColor: Colors.white,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
        ),
      ),
    );

    final darkTheme = ThemeData(
      useMaterial3: true,
      brightness: Brightness.dark,
      colorScheme: const ColorScheme(
        brightness: Brightness.dark,
        primary: accentGold,
        onPrimary: inkBrownText,
        secondary: accentGold,
        onSecondary: inkBrownText,
        error: Colors.redAccent,
        onError: Colors.white,
        surface: darkSurface,
        onSurface: parchmentBackground,
      ),
      scaffoldBackgroundColor: darkBackground,
      appBarTheme: const AppBarTheme(
        centerTitle: true,
        elevation: 0,
        backgroundColor: darkBackground,
        foregroundColor: parchmentBackground,
        titleTextStyle: TextStyle(
          color: parchmentBackground,
          fontSize: 20,
          fontWeight: FontWeight.w600,
        ),
      ),
      elevatedButtonTheme: ElevatedButtonThemeData(
        style: ElevatedButton.styleFrom(
          backgroundColor: accentGold,
          foregroundColor: inkBrownText,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
        ),
      ),
    );

    return MaterialApp.router(
      title: 'קול השיעורים',
      builder: (context, child) => ColoredBox(
        color: Theme.of(context).scaffoldBackgroundColor,
        child: Column(
          children: [
            Expanded(child: child ?? const SizedBox.shrink()),
            ListenableBuilder(
              listenable: router.routeInformationProvider,
              builder: (context, _) => SponsorBanner(
                compact:
                    router.routeInformationProvider.value.uri.path == '/admin',
              ),
            ),
          ],
        ),
      ),
      debugShowCheckedModeBanner: false,
      theme: lightTheme,
      darkTheme: darkTheme,
      themeMode: ThemeMode.system,
      locale: const Locale('he', 'IL'),
      supportedLocales: const [Locale('he', 'IL'), Locale('en', 'US')],
      localizationsDelegates: const [
        GlobalMaterialLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
        GlobalCupertinoLocalizations.delegate,
      ],
      routerConfig: router,
    );
  }
}
