import 'dart:async';
import 'dart:io';
import 'package:path/path.dart' as p;
import 'package:kol_hashiurim/services/log_service.dart';
import 'package:kol_hashiurim/services/process_runner.dart';
import 'package:kol_hashiurim/utils/ffmpeg_locator.dart';
import 'package:kol_hashiurim/utils/file_name_sanitizer.dart';
import 'package:kol_hashiurim/utils/move_file_without_replacing.dart';

typedef ProcessRunner =
    Future<ProcessResult> Function(
      String executable,
      List<String> arguments, {
      Duration? timeout,
    });

/// Document extensions selectable in addition to audio when the admin
/// enables document uploads in the settings (#13).
const documentExtensions = {
  '.pdf',
  '.doc',
  '.docx',
  '.xls',
  '.xlsx',
  '.txt',
};

class FileService {
  final LogService _logService;
  final ProcessRunner _processRunner;
  bool? _ffmpegAvailable;
  final Duration _ffmpegCheckTimeout;
  final Duration _ffmpegConversionTimeout;

  FileService(
    this._logService, {
    ProcessRunner? processRunner,
    Duration ffmpegCheckTimeout = const Duration(seconds: 5),
    Duration ffmpegConversionTimeout = const Duration(minutes: 10),
  }) : _processRunner = processRunner ?? runProcess,
       _ffmpegCheckTimeout = ffmpegCheckTimeout,
       _ffmpegConversionTimeout = ffmpegConversionTimeout;

  String _getSafeFileName(String newFileName) {
    final extension = p.extension(newFileName);
    final fallbackName = extension.isNotEmpty
        ? 'untitled$extension'
        : 'untitled';
    return sanitizeFileName(newFileName, fallback: fallbackName);
  }

  Future<void> _ensureFfmpegAvailable() async {
    if (_ffmpegAvailable == true) {
      return;
    }
    try {
      final result = await _processRunner(ffmpegExecutable(), [
        '-version',
      ], timeout: _ffmpegCheckTimeout);
      if (result.exitCode == 0) {
        _ffmpegAvailable = true;
        await _logService.logInfo('FFmpeg availability check passed.');
        return;
      }
      _ffmpegAvailable = false;
      await _logService.logError(
        'FFmpeg availability check failed (exit code ${result.exitCode}). StdOut: ${result.stdout}, StdErr: ${result.stderr}',
        null,
        StackTrace.current,
      );
      throw Exception(
        'FFmpeg is not available. Please install FFmpeg and ensure it is in your PATH.',
      );
    } on ProcessException catch (e, st) {
      _ffmpegAvailable = false;
      await _logService.logError(
        'FFmpeg availability check failed with ProcessException',
        e,
        st,
      );
      throw Exception(
        'Failed to execute ffmpeg. Please install FFmpeg and ensure it is in your PATH. Error: $e',
      );
    } on TimeoutException catch (e, st) {
      _ffmpegAvailable = false;
      await _logService.logError(
        'FFmpeg availability check timed out after $_ffmpegCheckTimeout.',
        e,
        st,
      );
      throw Exception(
        'FFmpeg availability check timed out. Please verify FFmpeg responsiveness and PATH settings.',
      );
    }
  }

  Future<List<File>> getAudioFiles(
    String directoryPath, {
    bool includeDocuments = false,
  }) async {
    _logService.logInfo(
      'Attempting to get audio files from: $directoryPath',
    ); // NEW
    final dir = Directory(directoryPath);
    if (!await dir.exists()) {
      _logService.logWarning('Directory does not exist: $directoryPath'); // NEW
      return [];
    }

    final List<File> audioFiles = [];
    final supportedExtensions = [
      '.mp3',
      '.wav',
      '.m4a',
      '.flac',
      '.aac',
      '.ogg',
      '.wma',
      '.aiff',
      '.alac',
      '.amr',
      '.opus',
      '.dsd',
      '.pcm',
      if (includeDocuments) ...documentExtensions,
    ];

    try {
      // NEW: Add try-catch for directory listing
      await for (final entity in dir.list()) {
        if (entity is File) {
          final extension = p.extension(entity.path).toLowerCase();
          if (supportedExtensions.contains(extension)) {
            audioFiles.add(entity);
          }
        }
      }
      _logService.logInfo(
        'Found ${audioFiles.length} audio files in $directoryPath.',
      ); // NEW
    } catch (e, st) {
      // NEW: Catch and log error
      _logService.logError(
        'Error listing directory $directoryPath for audio files',
        e,
        st,
      ); // NEW
    }
    return audioFiles;
  }

  Future<File> copyFile({
    required File sourceFile,
    required String destinationDirectory,
    required String newFileName,
  }) => _publishRecording(
    sourceFile: sourceFile,
    destinationDirectory: destinationDirectory,
    newFileName: newFileName,
    write: (temporary) async {
      await sourceFile.copy(temporary.path);
    },
  );

  Future<File> convertAndCopyFile({
    required File sourceFile,
    required String destinationDirectory,
    required String newFileName,
    required int bitrate,
  }) => _publishRecording(
    sourceFile: sourceFile,
    destinationDirectory: destinationDirectory,
    newFileName: newFileName,
    write: (temporary) async {
      await _ensureFfmpegAvailable();
      final result = await _processRunner(ffmpegExecutable(), [
        '-nostdin',
        '-i',
        sourceFile.path,
        '-b:a',
        '${bitrate}k',
        '-f',
        'mp3',
        temporary.path,
      ], timeout: _ffmpegConversionTimeout);
      if (result.exitCode != 0) {
        throw Exception('FFmpeg conversion failed: ${result.stderr}');
      }
    },
  );

  Future<File> _publishRecording({
    required File sourceFile,
    required String destinationDirectory,
    required String newFileName,
    required Future<void> Function(File) write,
  }) async {
    if (!await sourceFile.exists()) {
      throw FileSystemException('Source file does not exist', sourceFile.path);
    }
    final directory = await Directory(
      destinationDirectory,
    ).create(recursive: true);
    final safeName = _getSafeFileName(newFileName);
    final extension = p.extension(safeName);
    final stem = p.basenameWithoutExtension(safeName);
    final work = await directory.createTemp('.kol-upload-');
    final temporary = File(p.join(work.path, 'recording.part'));
    try {
      await write(temporary);
      if (!await temporary.exists() || await temporary.length() == 0) {
        throw FileSystemException('No recording was written', temporary.path);
      }
      for (var number = 1; ; number++) {
        final name = number == 1 ? safeName : '$stem ($number)$extension';
        final destination = File(p.join(directory.path, name));
        if (await moveFileWithoutReplacing(temporary, destination)) {
          _logService.logInfo('Recording published to ${destination.path}.');
          return destination;
        }
      }
    } catch (error, stackTrace) {
      await _logService.logError(
        'Failed to publish recording',
        error,
        stackTrace,
      );
      rethrow;
    } finally {
      try {
        if (await temporary.exists()) await temporary.delete();
        await work.delete();
      } on FileSystemException catch (error, stackTrace) {
        await _logService.logError(
          'Failed to clean up upload files',
          error,
          stackTrace,
        );
      }
    }
  }
}
