import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:kol_hashiurim/features/admin_panel/device_management_tab.dart';
import 'package:kol_hashiurim/utils/duration_probe.dart';

void main() {
  test('reads the length from the ffmpeg header line', () {
    const out = '  Duration: 01:02:03.50, start: 0.025057, bitrate: 128 kb/s';
    expect(
      parseFfmpegDuration(out),
      const Duration(hours: 1, minutes: 2, seconds: 3, milliseconds: 500),
    );
  });

  test('N/A length gives null', () {
    expect(parseFfmpegDuration('  Duration: N/A, bitrate: N/A'), isNull);
    expect(parseFfmpegDuration('nothing here'), isNull);
  });

  test('reads the last decoded time', () {
    const out =
        'size=N/A time=00:00:10.00 bitrate=N/A\r'
        'size=N/A time=00:12:34.56 bitrate=N/A speed=900x';
    expect(
      parseFfmpegDecodedTime(out),
      const Duration(minutes: 12, seconds: 34, milliseconds: 560),
    );
    expect(parseFfmpegDecodedTime('no progress'), isNull);
  });

  test('falls back to a full decode when the header has no length', () async {
    final calls = <List<String>>[];
    final result = await probeAudioDuration(
      File('x.mp3'),
      runner: (exe, args, {timeout}) async {
        calls.add(args);
        return args.contains('-f')
            ? ProcessResult(1, 0, '', 'time=00:05:00.00 bitrate=N/A')
            : ProcessResult(1, 1, '', 'Duration: N/A, bitrate: N/A');
      },
    );
    expect(result, const Duration(minutes: 5));
    expect(calls.length, 2);
  });

  test('uses the header length without decoding', () async {
    var calls = 0;
    final result = await probeAudioDuration(
      File('x.mp3'),
      runner: (exe, args, {timeout}) async {
        calls++;
        return ProcessResult(1, 1, '', 'Duration: 00:00:42.00, start: 0');
      },
    );
    expect(result, const Duration(seconds: 42));
    expect(calls, 1);
  });

  test('serial message names the user', () {
    expect(
      serialAlreadyTakenMessage('משה'),
      'המספר הסידורי כבר מזוהה במערכת עם המשתמש משה. '
      'מחק אותו תחילה ואז הגדר מחדש כאן.',
    );
    expect(serialAlreadyTakenMessage(null), contains('משתמש אחר'));
  });
}
