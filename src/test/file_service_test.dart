import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:kol_hashiurim/services/file_service.dart';
import 'package:kol_hashiurim/services/log_service.dart';
import 'package:path/path.dart' as p;

class _TestLogService extends LogService {
  @override
  Future<void> logInfo(String message) async {}

  @override
  Future<void> logUserActivity(String message) async {}

  @override
  Future<void> logWarning(String message) async {}

  @override
  Future<void> logError(
    String message, [
    dynamic error,
    StackTrace? stackTrace,
  ]) async {}
}

void main() {
  test(
    'simultaneous copies preserve every recording with the same name',
    () async {
      final root = await Directory.systemTemp.createTemp('copy-recordings-');
      addTearDown(() => root.delete(recursive: true));
      final destination = await Directory(
        p.join(root.path, 'lessons'),
      ).create();
      final existing = File(p.join(destination.path, 'lesson.wav'));
      final first = File(p.join(root.path, 'first.wav'));
      final second = File(p.join(root.path, 'second.wav'));
      await existing.writeAsString('existing');
      await first.writeAsString('first');
      await second.writeAsString('second');
      final service = FileService(_TestLogService());

      final published = await Future.wait([
        for (final source in [first, second])
          service.copyFile(
            sourceFile: source,
            destinationDirectory: destination.path,
            newFileName: 'lesson.wav',
          ),
      ]);

      expect(
        published.map((file) => p.basename(file.path)),
        unorderedEquals(['lesson (2).wav', 'lesson (3).wav']),
      );
      expect(await published[0].readAsString(), 'first');
      expect(await published[1].readAsString(), 'second');
      expect(await existing.readAsString(), 'existing');
      expect(await destination.list().toList(), hasLength(3));
    },
  );

  test(
    'failed FFmpeg conversion leaves the existing recording intact',
    () async {
      final root = await Directory.systemTemp.createTemp('ffmpeg-partial-');
      addTearDown(() => root.delete(recursive: true));
      final source = await File(
        p.join(root.path, 'source.wav'),
      ).writeAsString('input');
      final existing = await File(
        p.join(root.path, 'lesson.mp3'),
      ).writeAsString('existing');
      final service = FileService(
        _TestLogService(),
        processRunner: (executable, arguments, {timeout}) async {
          if (arguments.singleOrNull == '-version') {
            return ProcessResult(0, 0, 'ffmpeg version', '');
          }
          await File(arguments.last).writeAsString('partial');
          return ProcessResult(0, 1, '', 'conversion failed');
        },
      );

      await expectLater(
        service.convertAndCopyFile(
          sourceFile: source,
          destinationDirectory: root.path,
          newFileName: 'lesson.mp3',
          bitrate: 128,
        ),
        throwsException,
      );
      expect(await existing.readAsString(), 'existing');
      expect(await root.list().toList(), hasLength(2));
    },
  );

  test('convertAndCopyFile throws when FFmpeg is unavailable', () async {
    final tempDir = await Directory.systemTemp.createTemp('ffmpeg-missing-');
    addTearDown(() async {
      await tempDir.delete(recursive: true);
    });

    final sourceFile = File(p.join(tempDir.path, 'source.wav'));
    await sourceFile.writeAsString('audio');

    final fileService = FileService(
      _TestLogService(),
      processRunner: (executable, arguments, {timeout}) async {
        return ProcessResult(0, 1, '', 'ffmpeg missing');
      },
    );

    expect(
      () => fileService.convertAndCopyFile(
        sourceFile: sourceFile,
        destinationDirectory: tempDir.path,
        newFileName: 'output.mp3',
        bitrate: 128,
      ),
      throwsException,
    );
  });

  test('convertAndCopyFile creates output when FFmpeg succeeds', () async {
    final tempDir = await Directory.systemTemp.createTemp('ffmpeg-success-');
    addTearDown(() async {
      await tempDir.delete(recursive: true);
    });

    final sourceFile = File(p.join(tempDir.path, 'source.wav'));
    await sourceFile.writeAsString('audio');

    final fileService = FileService(
      _TestLogService(),
      processRunner: (executable, arguments, {timeout}) async {
        if (arguments.length == 1 && arguments.first == '-version') {
          return ProcessResult(0, 0, 'ffmpeg version', '');
        }
        final destinationPath = arguments.last;
        await File(destinationPath).writeAsString('converted');
        return ProcessResult(0, 0, '', '');
      },
    );

    final existing = await File(
      p.join(tempDir.path, 'output.mp3'),
    ).writeAsString('existing');
    final published = await fileService.convertAndCopyFile(
      sourceFile: sourceFile,
      destinationDirectory: tempDir.path,
      newFileName: 'output.mp3',
      bitrate: 128,
    );

    expect(p.basename(published.path), 'output (2).mp3');
    expect(await published.readAsString(), 'converted');
    expect(await existing.readAsString(), 'existing');
  });
}
