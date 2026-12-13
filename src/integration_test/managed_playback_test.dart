import 'dart:ffi';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:ffi/ffi.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:kol_hashiurim/core/database/database.dart';
import 'package:kol_hashiurim/core/providers/providers.dart';
import 'package:kol_hashiurim/features/uploader/wizard/preview_player.dart';
import 'package:kol_hashiurim/features/user_panel/screens/file_manager_screen.dart';
import 'package:kol_hashiurim/models/app_user.dart';
import 'package:kol_hashiurim/services/log_service.dart';
import 'package:path/path.dart' as p;
import 'package:win32/win32.dart' as win32;
import 'package:window_manager/window_manager.dart';

class _FixtureAuth extends AuthStateNotifier {
  _FixtureAuth(super.ref, User user) : super(enableDevicePolling: false) {
    state = AppUserState.user(user: user);
  }
}

class _FixtureLog extends LogService {
  final failures = <String>[];

  @override
  Future<void> logWarning(String message) async => failures.add(message);
}

const _cannotCreateSink = -1072875782; // MF_E_CANNOT_CREATE_SINK

// Read-only, synchronous probe in the test process/session. Open and close an
// idle shared-mode stream at the endpoint's own format, without playing audio.
void _probeRenderEndpoint(ValueChanged<String> trace) {
  bool report(String call, int hr) {
    trace(
      'AUDIO ENDPOINT $call: 0x${hr.toUnsigned(32).toRadixString(16).padLeft(8, '0')}',
    );
    return win32.SUCCEEDED(hr);
  }

  final com = win32.CoInitializeEx(nullptr, win32.COINIT_APARTMENTTHREADED);
  final ownsCom = report('CoInitializeEx', com);
  if (!ownsCom && com != win32.RPC_E_CHANGED_MODE) return;
  try {
    using((arena) {
      T own<T extends win32.IUnknown>(T object) {
        object.detach();
        arena.onReleaseAll(object.release);
        return object;
      }

      final clsid = win32.GUIDFromString(
        win32.CLSID_MMDeviceEnumerator,
        allocator: arena,
      );
      final iid = win32.GUIDFromString(
        win32.IID_IMMDeviceEnumerator,
        allocator: arena,
      );
      final enumeratorPtr = arena<Pointer<win32.COMObject>>();
      final created = win32.CoCreateInstance(
        clsid,
        nullptr,
        win32.CLSCTX_INPROC_SERVER,
        iid,
        enumeratorPtr.cast(),
      );
      if (!report('CoCreateInstance', created)) return;
      final enumerator = own(win32.IMMDeviceEnumerator(enumeratorPtr.cast()));
      final devicePtr = arena<Pointer<win32.COMObject>>();
      final found = enumerator.getDefaultAudioEndpoint(
        win32.eRender,
        win32.eMultimedia,
        devicePtr,
      );
      if (!report('GetDefaultAudioEndpoint(eRender,eMultimedia)', found)) {
        return;
      }
      final device = own(win32.IMMDevice(devicePtr.cast()));
      final clientId = win32.GUIDFromString(
        win32.IID_IAudioClient,
        allocator: arena,
      );
      final clientPtr = arena<Pointer<win32.COMObject>>();
      if (!report(
        'Activate(IAudioClient)',
        device.activate(clientId, win32.CLSCTX_ALL, nullptr, clientPtr.cast()),
      )) {
        return;
      }
      final client = own(win32.IAudioClient(clientPtr.cast()));
      final format = arena<Pointer<win32.WAVEFORMATEX>>();
      if (!report('GetMixFormat', client.getMixFormat(format))) return;
      try {
        report(
          'Initialize(shared, mix format)',
          client.initialize(
            win32.AUDCLNT_SHAREMODE_SHARED,
            0,
            0,
            0,
            format.value,
            nullptr,
          ),
        );
      } finally {
        win32.CoTaskMemFree(format.value);
      }
    });
  } on win32.COMException catch (error) {
    report('COM exception', error.hr);
  } catch (error) {
    trace('AUDIO ENDPOINT probe exception: $error');
  } finally {
    if (ownsCom) win32.CoUninitialize();
  }
}

Future<void> _until(
  WidgetTester tester,
  bool Function() condition,
  String description, {
  Duration timeout = const Duration(seconds: 10),
}) async {
  final clock = Stopwatch()..start();
  while (!condition()) {
    if (clock.elapsed >= timeout) fail('Timed out: $description');
    await tester.pump(const Duration(milliseconds: 40));
  }
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('real Windows restricted playback and wizard preview', (
    tester,
  ) async {
    expect(Platform.isWindows, isTrue);
    expect(Platform.environment['RUNNER_ENVIRONMENT'], 'github-hosted');
    expect(Platform.environment['GITHUB_ACTIONS'], 'true');
    const root = String.fromEnvironment('KHS_PLAYBACK_FIXTURE');
    final runnerTemp = Platform.environment['RUNNER_TEMP'];
    expect(runnerTemp, isNotNull);
    expect(p.isWithin(runnerTemp!, root), isTrue);
    // The Windows app runs in a separate process. Persist diagnostics in the
    // disposable fixture even if the test reporter only forwards a summary.
    final diagnostic = File(p.join(root, 'playback-diagnostics.txt'));
    var stage = 'read synthetic fixture';
    void trace(String message) {
      try {
        diagnostic.writeAsStringSync(
          '$message\n',
          mode: FileMode.append,
          flush: true,
        );
      } on FileSystemException catch (error) {
        // Diagnostic writes must not change the result of an assertion.
        debugPrint('Could not write managed playback diagnostics: $error');
      }
    }

    void enter(String next) {
      stage = next;
      trace('STAGE $stage');
    }

    enter(stage);
    const restricted = 'סדרה מורשית';
    const mp3Name = 'שיעור + # %23 (א).MP3';
    const wavName = 'שיעור + # %23 (ב).wav';
    const brokenName = 'לא ניתן לפענח.mp3';
    final files = [
      mp3Name,
      wavName,
      brokenName,
    ].map((name) => File(p.join(root, restricted, name))).toList();
    final database = AppDatabase.forTesting(NativeDatabase.memory());
    ProviderContainer? providers;
    Object? firstFailure;
    StackTrace? firstStack;
    void recordFailure(Object error, StackTrace stack) {
      if (firstFailure == null) {
        firstFailure = error;
        firstStack = stack;
        trace('FIRST FAILURE [$stage] ${error.runtimeType}: $error\n$stack');
      } else {
        trace(
          'ADDITIONAL FAILURE [$stage] ${error.runtimeType}: $error\n$stack',
        );
      }
    }

    final previousFlutterError = FlutterError.onError;
    FlutterError.onError = (details) {
      trace(
        'FRAMEWORK ERROR [$stage]: ${details.exceptionAsString()}\n${details.stack ?? ''}',
      );
      previousFlutterError?.call(details);
    };
    try {
      final originals = files.map((file) => file.readAsBytesSync()).toList();
      enter('seed restricted grant');
      final userId = await database.insertUser(
        UsersCompanion.insert(name: 'Fixture'),
      );
      final rabbiId = await database.insertRabbi(
        RabbisCompanion.insert(name: 'Fixture', targetPath: root),
      );
      final fixtureUser = User(
        id: userId,
        name: 'Fixture',
        signInMethod: SignInMethod.passwordOnly,
        isDisabled: false,
      );
      Future<void> grant(bool canManage) => database.setPermissionsForUser(
        userId,
        {
          rabbiId: [restricted],
        },
        manageFilesByRabbi: {rabbiId: canManage},
      );
      await grant(true);
      final roots = manageableRootsFor(
        await database.currentUploadPermissions(userId),
      );
      expect(roots.single.relativePath, restricted);
      final log = _FixtureLog();
      final container = providers = ProviderContainer(
        overrides: [
          databaseProvider.overrideWithValue(database),
          authStateProvider.overrideWith(
            (ref) => _FixtureAuth(ref, fixtureUser),
          ),
          logServiceProvider.overrideWithValue(log),
        ],
      );
      enter('initialize Windows window');
      await windowManager.ensureInitialized();
      await windowManager.show();
      final play = find.byTooltip('נגן');
      final pause = find.byTooltip('השהה');
      final slider = find.byType(Slider);
      final loading = find.text('טוען את קובץ השמע…');
      final error = find.text('לא ניתן לנגן את הקובץ');
      bool visible(Finder finder) => finder.evaluate().isNotEmpty;
      double position() => tester.widget<Slider>(slider).value;
      Future<void> loaded() => _until(tester, () {
        if (visible(error)) fail('Playback failed: ${log.failures}');
        return visible(play) &&
            visible(slider) &&
            tester.widget<Slider>(slider).max > 20000;
      }, 'controls and duration from native decoder');
      Future<void> open(String name) async {
        final earphones = find.descendant(
          of: find.widgetWithText(ListTile, name),
          matching: find.byTooltip('האזנה לשיעור'),
        );
        await _until(tester, () => visible(earphones), 'listed file: $name');
        await tester.tap(earphones);
        await tester.pump();
      }

      enter('probe default Windows render endpoint');
      _probeRenderEndpoint(trace);
      enter('mount file manager');
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(home: FileManagerScreen(roots: roots)),
        ),
      );
      for (final name in [mp3Name, wavName]) {
        final format = name == mp3Name ? 'MP3' : 'WAV';
        enter('$format: open and load native duration');
        await open(name);
        await loaded();
        enter('$format: restricted list and playback speed');
        expect(find.text('Outside.mp3'), findsNothing);
        await tester.tap(find.text('1.0x'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('1.5x'));
        await _until(tester, () => visible(find.text('1.5x')), 'speed changed');
        enter('$format: play and advance');
        await tester.tap(play);
        await _until(
          tester,
          () => visible(pause) && position() > 300,
          'native playback advances',
        );
        enter('$format: pause');
        await tester.tap(pause);
        await _until(tester, () => visible(play), 'playback paused');
        final paused = position();
        expect(
          paused,
          greaterThan(100),
          reason: 'decoder position after pause',
        );
        enter('$format: seek forward');
        await tester.tap(find.byTooltip('קדימה 10 שניות'));
        await _until(tester, () => position() > paused + 9000, 'seek forward');
        enter('$format: seek back');
        await tester.tap(find.byTooltip('אחורה 10 שניות'));
        await _until(
          tester,
          () => (position() - paused).abs() < 1000,
          'seek back',
        );
        enter('$format: stop and close');
        await tester.tap(find.byTooltip('עצור'));
        await _until(tester, () => position() < 100, 'stop returns to start');
        await tester.tap(find.byTooltip('סגירת האזנה'));
        await _until(tester, () => !visible(slider), 'preview closed');
      }
      enter('invalid MP3: native error before watchdog');
      await open(brokenName);
      await _until(
        tester,
        () => visible(error),
        'invalid audio reaches an error before the 15 second watchdog',
      );
      expect(loading, findsNothing);
      expect(log.failures.single, contains('decoder error'));
      expect(
        log.failures.single,
        isNot(contains('($_cannotCreateSink)')),
        reason:
            'Media Foundation sink creation failure cannot prove invalid-media handling',
      );
      enter('grant revocation: start playback');
      await open(mp3Name);
      await loaded();
      await tester.tap(play);
      await _until(
        tester,
        () => visible(pause) && position() > 300,
        'playback before grant loss',
      );
      enter('grant revocation: remove preview');
      await grant(false);
      await _until(
        tester,
        () => !visible(slider),
        'preview removed when the grant is revoked',
      );
      enter('wizard WAV: load and play');
      // The wizard uses the same native adapter; its WAV setup and controls must
      // still work. It uses a separate synthetic source (not the managed WAV).
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: PreviewPlayer(file: File(p.join(root, 'Wizard.wav'))),
          ),
        ),
      );
      await loaded();
      await tester.tap(play);
      await _until(
        tester,
        () => visible(pause) && position() > 300,
        'wizard playback advances',
      );
      enter('confirm managed source bytes and folder unchanged');
      // The source bytes and the contents of the managed folder are unchanged.
      for (var index = 0; index < files.length; index++) {
        expect(files[index].readAsBytesSync(), originals[index]);
      }
      expect(
        Directory(
          p.join(root, restricted),
        ).listSync().map((entry) => p.basename(entry.path)),
        unorderedEquals([mp3Name, wavName, brokenName]),
      );
    } catch (error, stack) {
      recordFailure(error, stack);
    } finally {
      // Flutter may keep the failed test's tree mounted. Always unmount it
      // before disposing the externally owned provider container and DB.
      final frameworkError = tester.takeException();
      if (frameworkError != null) {
        recordFailure(frameworkError, StackTrace.current);
      }
      enter('unmount and dispose fixture');
      try {
        await tester.pumpWidget(const SizedBox.shrink());
      } catch (error, stack) {
        recordFailure(error, stack);
      }
      final unmountError = tester.takeException();
      if (unmountError != null) {
        recordFailure(unmountError, StackTrace.current);
      }
      try {
        providers?.dispose();
      } catch (error, stack) {
        recordFailure(error, stack);
      }
      try {
        await database.close();
      } catch (error, stack) {
        recordFailure(error, stack);
      } finally {
        FlutterError.onError = previousFlutterError;
      }
    }
    if (firstFailure != null) {
      Error.throwWithStackTrace(firstFailure!, firstStack!);
    }
    trace('PASS managed playback assertions and fixture cleanup');
  });
}
