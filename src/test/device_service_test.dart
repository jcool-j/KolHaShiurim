import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:kol_hashiurim/models/device_info.dart';
import 'package:kol_hashiurim/services/device_service.dart';

import 'helpers/test_log_service.dart';

void main() {
  test(
    'a different device at the same mount does not match the source',
    () async {
      final source = ConnectedDeviceInfo(
        mountPath: p.absolute('removable'),
        serialNumber: 'ABCD-1234',
      );
      var devices = [source];
      final service = DeviceService(
        TestLogService(),
        scanDevices: () async => devices,
      );
      addTearDown(service.dispose);

      expect(await service.isDeviceMounted(source), isTrue);
      devices = [
        ConnectedDeviceInfo(
          mountPath: source.mountPath,
          serialNumber: 'FFFF-1111',
        ),
      ];
      expect(await service.isDeviceMounted(source), isFalse);
    },
  );

  test(
    'VolumeID lookup prefers the application directory, then PATH',
    () async {
      final root = await Directory.systemTemp.createTemp('volumeid_lookup_');
      try {
        final appDirectory = await Directory(p.join(root.path, 'app')).create();
        final pathDirectory = await Directory(
          p.join(root.path, 'path'),
        ).create();
        final appExecutable = p.join(appDirectory.path, 'KolHaShiurim.exe');
        final pathTool = File(p.join(pathDirectory.path, 'Volumeid.exe'));
        await pathTool.writeAsBytes([1]);

        expect(
          await findVolumeIdExecutable(
            applicationExecutable: appExecutable,
            pathEnvironment: pathDirectory.path,
          ),
          pathTool.path,
        );

        final appTool = File(p.join(appDirectory.path, 'Volumeid.exe'));
        await appTool.writeAsBytes([1]);
        expect(
          await findVolumeIdExecutable(
            applicationExecutable: appExecutable,
            pathEnvironment: pathDirectory.path,
          ),
          appTool.path,
        );

        await appTool.writeAsBytes([]);
        await pathTool.delete();
        expect(
          await findVolumeIdExecutable(
            applicationExecutable: appExecutable,
            pathEnvironment: pathDirectory.path,
          ),
          isNull,
        );
      } finally {
        await root.delete(recursive: true);
      }
    },
  );

  group('classifyVolumeIdFailure', () {
    test('success is not a failure', () {
      expect(classifyVolumeIdFailure(ProcessResult(1, 0, '', '')), isNull);
    });

    test('first-run Sysinternals license requirement is detected', () {
      for (final result in [
        ProcessResult(
          1,
          1,
          'Volumeid v2.1 - Sets disk volume id\r\n',
          'This is the first run of this program. '
              'You must accept EULA to continue.\r\n',
        ),
        ProcessResult(1, 1, '', 'The EULA has not yet been accepted.'),
      ]) {
        expect(
          classifyVolumeIdFailure(result),
          VolumeIdFailureReason.licenseNotAccepted,
        );
      }
    });

    test('elevation and access denied are separate results', () {
      expect(
        classifyVolumeIdFailure(
          ProcessResult(1, 1, '', 'This operation requires elevation.'),
        ),
        VolumeIdFailureReason.elevationRequired,
      );
      expect(
        classifyVolumeIdFailure(ProcessResult(1, 1, '', 'Access is denied.')),
        VolumeIdFailureReason.accessDenied,
      );
    });

    test('classifies an explicit boot sector or volume ID write error', () {
      for (final message in [
        'Error writing boot sector of drive E.',
        'Error writing volume ID',
      ]) {
        expect(
          classifyVolumeIdFailure(ProcessResult(1, 1, '', message)),
          VolumeIdFailureReason.writeFailed,
        );
      }
    });

    test('nonzero exit without a known diagnostic is unknown', () {
      for (final result in [
        ProcessResult(1, 1, '', ''),
        ProcessResult(
          1,
          1,
          'Volumeid v2.1\nUsage: volumeid [drive] [id] [-accepteula]',
          'Invalid drive.',
        ),
      ]) {
        expect(classifyVolumeIdFailure(result), VolumeIdFailureReason.unknown);
      }
    });
  });

  test('getConnectedDevices avoids overlapping scans', () async {
    final completer = Completer<List<ConnectedDeviceInfo>>();
    var scanCount = 0;

    final service = DeviceService(
      TestLogService(),
      scanDevices: () async {
        scanCount++;
        return completer.future;
      },
    );

    final firstScan = service.getConnectedDevices();
    final secondScan = service.getConnectedDevices();

    completer.complete([
      ConnectedDeviceInfo(mountPath: '/mnt/usb', serialNumber: 'ABCD-1234'),
    ]);

    final results = await Future.wait([firstScan, secondScan]);
    expect(results[0], hasLength(1));
    expect(results[1], hasLength(1));
    expect(scanCount, 1);

    service.dispose();
  });

  test('a hung scan times out and is reported as failed', () async {
    final service = DeviceService(
      TestLogService(),
      scanDevices: () => Completer<List<ConnectedDeviceInfo>>().future,
      scanTimeout: const Duration(milliseconds: 50),
    );
    addTearDown(service.dispose);

    expect(await service.getConnectedDevices(), isEmpty);
    expect(service.lastScanFailed, isTrue);
  });
}
