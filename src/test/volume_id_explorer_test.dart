import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:kol_hashiurim/services/volume_id_explorer.dart';
import 'package:path/path.dart' as p;

void main() {
  test(
    'reveals the exact installed file without interpreting its path',
    () async {
      final root = await Directory.systemTemp.createTemp('volumeid_explorer_');
      addTearDown(() => root.delete(recursive: true));
      final directory = await Directory(
        p.join(root.path, 'קול השיעורים, ניהול & תמיכה'),
      ).create();
      final executable = await File(
        p.join(directory.path, 'VolumeID.exe'),
      ).writeAsBytes([1]);
      final selected = <String>[];

      Future<void> selectFile(String path) async => selected.add(path);

      await revealVolumeIdInExplorer(executable.path, selectFile: selectFile);
      expect(selected, [executable.path]);

      // Another copy is available, but the error action must not fall back to it.
      await File(p.join(root.path, 'Volumeid.exe')).writeAsBytes([1]);
      await executable.delete();
      await expectLater(
        revealVolumeIdInExplorer(executable.path, selectFile: selectFile),
        throwsA(isA<FileSystemException>()),
      );
      expect(selected, [executable.path]);
    },
  );

  test(
    'does not select a relative path, another filename, or an empty file',
    () async {
      final root = await Directory.systemTemp.createTemp('volumeid_explorer_');
      addTearDown(() => root.delete(recursive: true));
      final other = await File(
        p.join(root.path, 'other.exe'),
      ).writeAsBytes([1]);
      final empty = await File(p.join(root.path, 'Volumeid.exe')).create();
      Future<void> unexpected(String path) async => fail('Selected $path');

      for (final invalid in ['Volumeid.exe', other.path]) {
        await expectLater(
          revealVolumeIdInExplorer(invalid, selectFile: unexpected),
          throwsArgumentError,
        );
      }
      await expectLater(
        revealVolumeIdInExplorer(empty.path, selectFile: unexpected),
        throwsA(isA<FileSystemException>()),
      );
    },
  );
}
