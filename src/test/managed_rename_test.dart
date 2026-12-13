import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:kol_hashiurim/utils/managed_path_operations.dart';
import 'package:path/path.dart' as path;

void main() {
  test(
    'managed rename preserves occupied files and moves into a free name',
    () {
      final area = Directory.systemTemp.createTempSync('khs-rename-');
      addTearDown(() => area.deleteSync(recursive: true));
      final source = File(path.join(area.path, 'first.mp3'))
        ..writeAsStringSync('first lesson');
      final occupied = File(path.join(area.path, 'second.mp3'))
        ..writeAsStringSync('second lesson');
      final free = File(path.join(area.path, 'third.mp3'));
      expect(
        renameManagedEntryWithoutReplacing(source.path, occupied.path),
        isFalse,
      );
      expect(source.readAsStringSync(), 'first lesson');
      expect(occupied.readAsStringSync(), 'second lesson');
      expect(
        renameManagedEntryWithoutReplacing(source.path, free.path),
        isTrue,
      );
      expect(source.existsSync(), isFalse);
      expect(free.readAsStringSync(), 'first lesson');
      expect(occupied.readAsStringSync(), 'second lesson');
    },
    skip: !Platform.isWindows,
  );

  test(
    'managed directory rename preserves an occupied destination',
    () {
      final area = Directory.systemTemp.createTempSync('khs-dir-rename-');
      addTearDown(() => area.deleteSync(recursive: true));
      final source = Directory(path.join(area.path, 'Daily'))..createSync();
      final occupied = Directory(path.join(area.path, 'Weekly'))..createSync();
      final free = Directory(path.join(area.path, 'Monthly'));
      final daily = File(path.join(source.path, 'daily.mp3'))
        ..writeAsStringSync('daily lesson');
      final weekly = File(path.join(occupied.path, 'weekly.mp3'))
        ..writeAsStringSync('weekly lesson');
      expect(
        renameManagedEntryWithoutReplacing(source.path, occupied.path),
        isFalse,
      );
      expect(daily.readAsStringSync(), 'daily lesson');
      expect(weekly.readAsStringSync(), 'weekly lesson');
      expect(
        renameManagedEntryWithoutReplacing(source.path, free.path),
        isTrue,
      );
      expect(source.existsSync(), isFalse);
      expect(
        File(path.join(free.path, 'daily.mp3')).readAsStringSync(),
        'daily lesson',
      );
      expect(weekly.readAsStringSync(), 'weekly lesson');
    },
    skip: !Platform.isWindows,
  );

  test('non-Windows host has no unsafe rename fallback', () {
    final area = Directory.systemTemp.createTempSync('khs-rename-unsupported-');
    addTearDown(() => area.deleteSync(recursive: true));
    final source = File(path.join(area.path, 'first.mp3'))
      ..writeAsStringSync('first lesson');
    final occupied = File(path.join(area.path, 'second.mp3'))
      ..writeAsStringSync('second lesson');
    expect(canRenameManagedEntry, isFalse);
    expect(
      () => renameManagedEntryWithoutReplacing(source.path, occupied.path),
      throwsUnsupportedError,
    );
    expect(source.readAsStringSync(), 'first lesson');
    expect(occupied.readAsStringSync(), 'second lesson');
  }, skip: Platform.isWindows);
}
