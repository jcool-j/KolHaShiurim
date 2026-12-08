import 'dart:io';

import 'package:kol_hashiurim/services/file_service.dart' show ProcessRunner;
import 'package:kol_hashiurim/services/process_runner.dart';
import 'package:kol_hashiurim/utils/ffmpeg_locator.dart';

Duration? _parseClock(String h, String m, String s) {
  final hours = int.tryParse(h);
  final minutes = int.tryParse(m);
  final seconds = double.tryParse(s);
  if (hours == null || minutes == null || seconds == null) return null;
  return Duration(
    microseconds: ((hours * 3600 + minutes * 60 + seconds) * 1000000).round(),
  );
}

/// Reads the length from the text ffmpeg prints for `ffmpeg -i file`
/// ("Duration: 00:12:34.56, start: ..."). Null when it says N/A or is missing.
Duration? parseFfmpegDuration(String output) {
  final match = RegExp(
    r'Duration:\s*(\d+):(\d{2}):(\d{2}(?:\.\d+)?)',
  ).firstMatch(output);
  if (match == null) return null;
  final d = _parseClock(match[1]!, match[2]!, match[3]!);
  return (d == null || d <= Duration.zero) ? null : d;
}

/// Reads the length from the last progress line of a full decode
/// ("time=00:12:34.56"). Used when the file header has no length.
Duration? parseFfmpegDecodedTime(String output) {
  final matches = RegExp(
    r'time=(\d+):(\d{2}):(\d{2}(?:\.\d+)?)',
  ).allMatches(output).toList();
  if (matches.isEmpty) return null;
  final last = matches.last;
  final d = _parseClock(last[1]!, last[2]!, last[3]!);
  return (d == null || d <= Duration.zero) ? null : d;
}

/// Finds the length of an audio file with ffmpeg: first from the header, and
/// when the header has none (some recorders and variable-bit-rate files),
/// by reading through the audio once. Null when both fail.
Future<Duration?> probeAudioDuration(File file, {ProcessRunner? runner}) async {
  final run = runner ?? runProcess;
  final ffmpeg = ffmpegExecutable();
  try {
    // ffmpeg exits with an error here (no output file), but still prints the
    // length on stderr.
    final header = await run(ffmpeg, [
      '-hide_banner',
      '-i',
      file.path,
    ], timeout: const Duration(seconds: 20));
    final fromHeader = parseFfmpegDuration(
      '${header.stderr}\n${header.stdout}',
    );
    if (fromHeader != null) return fromHeader;
  } catch (_) {
    // Fall through to the decode pass.
  }
  try {
    final decode = await run(ffmpeg, [
      '-hide_banner',
      '-i',
      file.path,
      '-vn',
      '-f',
      'null',
      '-',
    ], timeout: const Duration(minutes: 2));
    return parseFfmpegDecodedTime('${decode.stderr}\n${decode.stdout}');
  } catch (_) {
    return null;
  }
}
