import 'dart:async';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:kol_hashiurim/models/device_info.dart';
import 'package:kol_hashiurim/services/log_service.dart';
import 'package:kol_hashiurim/services/device_scanner_isolate.dart';

typedef DeviceScanner = Future<List<ConnectedDeviceInfo>> Function();

/// The optional Microsoft tool was not found in the configured search paths.
class VolumeIdNotFoundException implements Exception {
  const VolumeIdNotFoundException();

  @override
  String toString() => 'Volumeid.exe was not found beside the app or on PATH.';
}

/// A failed VolumeID run. Keep its output available for diagnostic logs.
class VolumeIdProcessException implements Exception {
  const VolumeIdProcessException(
    this.reason,
    this.result, {
    this.executablePath,
  });

  final VolumeIdFailureReason reason;
  final ProcessResult result;
  final String? executablePath;

  @override
  String toString() =>
      'VolumeID ${reason.name} (exit code ${result.exitCode}). '
      'StdOut: ${result.stdout}. StdErr: ${result.stderr}';
}

enum VolumeIdFailureReason {
  licenseNotAccepted,
  elevationRequired,
  accessDenied,
  writeFailed,
  unknown,
}

/// Returns null on success. The exit code alone does not distinguish the
/// first-run license requirement from other VolumeID failures (#80).
VolumeIdFailureReason? classifyVolumeIdFailure(ProcessResult result) {
  if (result.exitCode == 0) return null;
  final output = '${result.stdout}\n${result.stderr}'.toLowerCase();
  if (RegExp(
    r'\b(?:must|need to|have to|required to)\s+(?:first\s+)?accept\b[^.]*\b(?:license|eula)\b'
    r'|\b(?:license(?: agreement)?|eula)\b[^.]*\b(?:not (?:yet )?(?:been )?accepted|must be accepted)\b',
  ).hasMatch(output)) {
    return VolumeIdFailureReason.licenseNotAccepted;
  }
  if (RegExp(
    r'\b(?:requires? elevation|elevation required|run (?:this (?:tool|program) )?as (?:an? )?administrator)\b',
  ).hasMatch(output)) {
    return VolumeIdFailureReason.elevationRequired;
  }
  if (output.contains('access is denied') || output.contains('access denied')) {
    return VolumeIdFailureReason.accessDenied;
  }
  if (RegExp(
    r'\b(?:error (?:while )?writing (?:the )?(?:boot sector|volume id)|'
    r'(?:unable|failed) to write (?:to )?(?:the )?(?:boot sector|volume id|volume)\b|'
    r'(?:the )?(?:disk|drive|volume) is write[- ]protected\b)',
  ).hasMatch(output)) {
    return VolumeIdFailureReason.writeFailed;
  }
  return VolumeIdFailureReason.unknown;
}

Future<String?> findVolumeIdExecutable({
  String? applicationExecutable,
  String? pathEnvironment,
}) async {
  final executable = applicationExecutable ?? Platform.resolvedExecutable;
  final searchDirectories = [
    p.dirname(executable),
    ...(pathEnvironment ?? Platform.environment['PATH'] ?? '').split(';'),
  ];
  for (final directory in searchDirectories) {
    final trimmed = directory.trim().replaceAll(RegExp(r'^"|"$'), '');
    if (trimmed.isEmpty) continue;
    final candidate = File(p.absolute(trimmed, 'Volumeid.exe'));
    if (await candidate.exists() && await candidate.length() > 0) {
      return candidate.path;
    }
  }
  return null;
}

class DeviceService {
  final _controller = StreamController<List<ConnectedDeviceInfo>>.broadcast();
  final LogService _logService;
  Timer? _pollingTimer;
  Future<List<ConnectedDeviceInfo>>? _scanFuture;
  final DeviceScanner _scanDevices;
  static const _pollingInterval = Duration(seconds: 4);

  final Duration _scanTimeout;

  DeviceService(
    this._logService, {
    DeviceScanner? scanDevices,
    Duration scanTimeout = const Duration(seconds: 10),
  }) : _scanDevices = scanDevices ?? _scanDevicesViaIsolate,
       _scanTimeout = scanTimeout {
    _logService.logInfo('DeviceService initialized (Isolate Mode).');
  }

  Stream<List<ConnectedDeviceInfo>> watchConnectedDevices() =>
      _controller.stream.distinct((a, b) => _areEqual(a, b));

  Future<List<ConnectedDeviceInfo>> getConnectedDevices() async {
    _scanFuture ??= _performScan();
    return _scanFuture!;
  }

  /// True when the latest scan failed or timed out, so an empty list does not
  /// mean that no device is connected.
  bool get lastScanFailed => _lastScanFailed;

  /// The connected device with this serial, wherever it is mounted now.
  Future<ConnectedDeviceInfo?> findBySerial(String serial) async {
    final current = await getConnectedDevices();
    for (final device in current) {
      if (device.serialNumber == serial) return device;
    }
    return null;
  }

  Future<bool> isDeviceMounted(ConnectedDeviceInfo expected) async {
    final current = await getConnectedDevices();
    return current.any(
      (device) =>
          device.serialNumber == expected.serialNumber &&
          p.equals(device.mountPath, expected.mountPath),
    );
  }

  void startPolling() {
    if (_pollingTimer?.isActive ?? false) {
      return;
    }
    _logService.logInfo('Starting device polling via Isolate.');
    _performScanAndEmit();
    _pollingTimer = Timer.periodic(
      _pollingInterval,
      (_) => _performScanAndEmit(),
    );
  }

  void stopPolling() {
    if (_pollingTimer?.isActive ?? false) {
      _pollingTimer?.cancel();
      _pollingTimer = null;
      _logService.logInfo('Device polling stopped.');
    }
  }

  Future<void> _performScanAndEmit() async {
    try {
      final devices = await getConnectedDevices();
      if (_lastScanFailed) {
        // A failed scan must not look like "all devices disappeared" -
        // keep the last known list instead of emitting [] (#20).
        _logService.logWarning(
          'Skipping device list update after a failed scan.',
        );
        return;
      }
      if (!_controller.isClosed) {
        _controller.add(devices);
      }
    } catch (e, st) {
      _logService.logError('Error in polling loop', e, st);
    }
  }

  bool _lastScanFailed = false;

  Future<List<ConnectedDeviceInfo>> _performScan() async {
    try {
      final result = await _scanDevices().timeout(_scanTimeout);
      _lastScanFailed = false;
      return result;
    } catch (e, st) {
      _logService.logError('Device scan failed or timed out', e, st);
      _lastScanFailed = true;
      return [];
    } finally {
      _scanFuture = null;
    }
  }

  static Future<List<ConnectedDeviceInfo>> _scanDevicesViaIsolate() async {
    final isolateResults = await compute(scanDevicesSync, null);
    final devices = isolateResults
        .map(
          (d) => ConnectedDeviceInfo(mountPath: d.path, serialNumber: d.serial),
        )
        .toList();

    devices.sort((a, b) => a.mountPath.compareTo(b.mountPath));
    return devices;
  }

  bool _areEqual(List<ConnectedDeviceInfo> a, List<ConnectedDeviceInfo> b) {
    if (a.length != b.length) return false;
    final first = a.map((d) => (d.serialNumber, d.mountPath)).toSet();
    final second = b.map((d) => (d.serialNumber, d.mountPath)).toSet();
    return first.length == second.length && first.containsAll(second);
  }

  Future<String> changeVolumeSerialNumber(String mount, String serial) async {
    // Resume polling afterwards only when it was running before.
    final wasPolling = _pollingTimer?.isActive ?? false;
    void resumePolling() {
      if (wasPolling) startPolling();
    }

    stopPolling();
    _logService.logUserActivity('Changing serial for $mount to $serial.');

    if (!Platform.isWindows) {
      resumePolling();
      throw UnsupportedError(
        'Volume serial changes are only supported on Windows.',
      );
    }
    final s = serial.replaceAll('-', '');
    if (!RegExp(r'^[0-9A-Fa-f]{8}$').hasMatch(s)) {
      resumePolling();
      throw const FormatException('Use 8 hex digits, e.g. 1234ABCD.');
    }
    final formatted = '${s.substring(0, 4)}-${s.substring(4)}';

    try {
      final normalizedMount = _normalizeMountPath(mount);
      if (!await Directory(normalizedMount).exists()) {
        throw FileSystemException(
          'Mount path is not available',
          normalizedMount,
        );
      }
      final volumeIdPath = await findVolumeIdExecutable();
      if (volumeIdPath == null) {
        throw const VolumeIdNotFoundException();
      }

      final result = await Process.run(volumeIdPath, [
        normalizedMount.substring(0, 2),
        formatted,
      ]);

      final failure = classifyVolumeIdFailure(result);
      if (failure != null) {
        throw VolumeIdProcessException(
          failure,
          result,
          executablePath: volumeIdPath,
        );
      }

      _logService.logUserActivity('Serial changed successfully.');
      return 'Serial changed to $formatted. Replug device.';
    } catch (e, st) {
      _logService.logError('Error running volumeid.exe', e, st);
      rethrow;
    } finally {
      resumePolling();
    }
  }

  String _normalizeMountPath(String mount) {
    final trimmed = mount.trim();
    if (trimmed.isEmpty) {
      throw const FormatException('Mount path cannot be empty.');
    }
    final normalized = trimmed.endsWith('\\') ? trimmed : '$trimmed\\';
    if (!RegExp(r'^[A-Za-z]:\\$').hasMatch(normalized)) {
      throw FormatException('Mount path must be a drive root like "F:\\".');
    }
    return normalized;
  }

  void dispose() {
    stopPolling();
    if (!_controller.isClosed) {
      _controller.close();
    }
  }
}
