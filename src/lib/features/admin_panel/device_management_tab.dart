import 'dart:io';
import 'dart:math';
import 'package:drift/drift.dart' as drift;
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:kol_hashiurim/core/database/database.dart';
import 'package:kol_hashiurim/core/providers/providers.dart';
import 'package:kol_hashiurim/models/device_info.dart';
import 'package:kol_hashiurim/services/device_service.dart';
import 'package:kol_hashiurim/services/log_service.dart';
import 'package:kol_hashiurim/tray/admin_elevation.dart';
import 'package:path/path.dart' as p;

/// Opens the add-device dialog with [userId] already selected, so adding a
/// user with device sign-in is a single flow.
Future<void> showAddDeviceForUser(BuildContext context, int userId) {
  return showDialog<void>(
    context: context,
    barrierDismissible: false,
    builder: (context) => _DeviceDialog(initialUserId: userId),
  );
}

class DeviceManagementTab extends ConsumerWidget {
  const DeviceManagementTab({super.key});
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final devicesAsync = ref.watch(allDevicesProvider);
    final logService = ref.read(logServiceProvider);
    return Scaffold(
      floatingActionButton: FloatingActionButton.extended(
        icon: const Icon(Icons.add),
        label: const Text('הוסף התקן'),
        onPressed: () {
          logService.logUserActivity('Admin opened "Add Device" dialog.');
          _showDeviceDialog(context, ref);
        },
      ),
      body: devicesAsync.when(
        data: (devices) => ListView.builder(
          padding: const EdgeInsets.fromLTRB(8.0, 8.0, 8.0, 88.0),
          itemCount: devices.length,
          itemBuilder: (context, index) {
            final deviceWithUser = devices[index];
            final device = deviceWithUser.device;
            final user = deviceWithUser.user;
            return Card(
              margin: const EdgeInsets.symmetric(vertical: 4),
              child: ListTile(
                leading: const Icon(Icons.memory),
                title: Text(
                  'מספר סידורי: ${device.serialNumber}',
                  style: const TextStyle(fontWeight: FontWeight.bold),
                ),
                subtitle: Text(
                  'משוייך ל: ${user.name}\nנתיב מקור: ${device.sourcePath.isEmpty ? 'שורש הכונן' : device.sourcePath}',
                ),
                isThreeLine: true,
                trailing: IconButton(
                  icon: const Icon(Icons.delete_outline),
                  color: Theme.of(context).colorScheme.error,
                  tooltip: 'מחק התקן',
                  onPressed: () => _showDeleteConfirmation(
                    context,
                    'התקן',
                    device.serialNumber,
                    () async {
                      try {
                        await ref
                            .read(databaseProvider)
                            .deleteDevice(device.id);
                        logService.logUserActivity(
                          'Admin deleted device: ${device.serialNumber} (ID: ${device.id})',
                        );
                      } catch (e, st) {
                        logService.logError(
                          'Failed to delete device: ${device.serialNumber}',
                          e,
                          st,
                        );
                        if (context.mounted) {
                          ScaffoldMessenger.of(context).showSnackBar(
                            const SnackBar(
                              content: Text(
                                'שגיאה במחיקת התקן. פרטים נוספים ביומן.',
                              ),
                              backgroundColor: Colors.red,
                            ),
                          );
                        }
                      }
                    },
                  ),
                ),
                onTap: () {
                  logService.logUserActivity(
                    'Admin opened "Edit Device" dialog for device: ${device.serialNumber}',
                  );
                  _showDeviceDialog(context, ref, device: device);
                },
              ),
            );
          },
        ),
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (e, st) {
          logService.logError('Error loading devices data', e, st);
          return Center(child: Text('Error: $e'));
        },
      ),
    );
  }

  void _showDeviceDialog(
    BuildContext context,
    WidgetRef ref, {
    Device? device,
  }) {
    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (context) => _DeviceDialog(device: device),
    );
  }

  void _showDeleteConfirmation(
    BuildContext context,
    String itemType,
    String itemName,
    VoidCallback onDelete,
  ) {
    showDialog(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('אישור מחיקה'),
        content: Text(
          'האם למחוק את ה$itemType "$itemName"?\nפעולה זו אינה הפיכה.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('ביטול'),
          ),
          FilledButton.tonal(
            style: FilledButton.styleFrom(
              backgroundColor: Theme.of(context).colorScheme.errorContainer,
              foregroundColor: Theme.of(context).colorScheme.onErrorContainer,
            ),
            onPressed: () {
              onDelete();
              Navigator.of(context).pop();
            },
            child: const Text('מחק'),
          ),
        ],
      ),
    );
  }
}

class _DeviceDialog extends ConsumerStatefulWidget {
  final Device? device;
  final int? initialUserId;
  const _DeviceDialog({this.device, this.initialUserId});
  @override
  ConsumerState<_DeviceDialog> createState() => __DeviceDialogState();
}

class __DeviceDialogState extends ConsumerState<_DeviceDialog> {
  late TextEditingController _serialController;
  late TextEditingController _sourcePathController;
  int? _selectedUserId;
  final _formKey = GlobalKey<FormState>();
  String? _mountPath;
  bool _isLoading = false;
  bool _isChangingSerial = false;
  String? _serialChangeError;
  late bool _restrictSourcePath;
  late bool _isDisabled;
  late final LogService _logService;
  @override
  void initState() {
    super.initState();
    _logService = ref.read(logServiceProvider);
    _serialController = TextEditingController(
      text: widget.device?.serialNumber,
    );
    _sourcePathController = TextEditingController(
      text: widget.device?.sourcePath,
    );
    _selectedUserId = widget.device?.userId ?? widget.initialUserId;
    _restrictSourcePath = widget.device?.restrictSourcePath ?? true;
    _isDisabled = widget.device?.isDisabled ?? false;
    _mountPath = null;
    if (widget.device != null) {
      _findCurrentMountPath();
    }
  }

  @override
  void dispose() {
    _serialController.dispose();
    _sourcePathController.dispose();
    super.dispose();
  }

  Future<void> _findCurrentMountPath() async {
    if (widget.device == null) return;
    _logService.logInfo(
      'Attempting to find current mount path for device serial: ${widget.device!.serialNumber}',
    );
    try {
      final devices = await ref
          .read(deviceServiceProvider)
          .getConnectedDevices();
      final ConnectedDeviceInfo connectedDevice = devices.firstWhere(
        (d) => d.serialNumber == widget.device!.serialNumber,
      );
      if (mounted) {
        setState(() {
          _mountPath = connectedDevice.mountPath;
        });
        _logService.logInfo(
          'Found mount path for ${widget.device!.serialNumber}: $_mountPath',
        );
      }
    } catch (e) {
      _logService.logInfo(
        'Mount path not found for device ${widget.device!.serialNumber}: $e',
      );
    }
  }

  String _generateRandomSerial() {
    final random = Random();
    const chars = 'ABCDEF0123456789';
    final part1 = String.fromCharCodes(
      Iterable.generate(
        4,
        (_) => chars.codeUnitAt(random.nextInt(chars.length)),
      ),
    );
    final part2 = String.fromCharCodes(
      Iterable.generate(
        4,
        (_) => chars.codeUnitAt(random.nextInt(chars.length)),
      ),
    );
    final generatedSerial = '$part1-$part2';
    _logService.logInfo('Generated random serial number: $generatedSerial');
    return generatedSerial;
  }

  Future<void> _locateDevice() async {
    setState(() => _isLoading = true);
    _logService.logUserActivity('Admin initiated device location process.');
    try {
      _logService.logInfo(
        'Pre-fetching connected devices before showing dialog.',
      );
      final connectedDevices = await ref
          .read(deviceServiceProvider)
          .getConnectedDevices();
      if (!mounted) return;
      final selectedPath = await FilePicker.platform.getDirectoryPath(
        lockParentWindow: true,
        dialogTitle: 'בחר תיקיית מקור מההתקן החיצוני',
      );
      if (selectedPath == null) {
        _logService.logInfo('User cancelled directory picker.');
        return;
      }
      _logService.logInfo('User selected path: $selectedPath');
      ConnectedDeviceInfo? foundDrive;
      try {
        foundDrive = connectedDevices.firstWhere(
          (d) =>
              p.equals(selectedPath, d.mountPath) ||
              p.isWithin(d.mountPath, selectedPath),
        );
      } on StateError {
        foundDrive = null;
      }
      if (foundDrive == null) {
        _logService.logWarning(
          'Selected path ($selectedPath) is not on a recognized external drive.',
        );
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              content: Text("התיקיה שנבחרה אינה נמצאת על כונן חיצוני מזוהה."),
            ),
          );
        }
        return;
      }
      final validDrive = foundDrive;
      String relativePath = p.relative(
        selectedPath,
        from: validDrive.mountPath,
      );
      if (relativePath == '.') {
        relativePath = '';
      }
      setState(() {
        _mountPath = validDrive.mountPath;
        _serialController.text = validDrive.serialNumber;
        _sourcePathController.text = relativePath;
      });
      _logService.logInfo(
        'Device located successfully. MountPath: ${validDrive.mountPath}, Serial: ${validDrive.serialNumber}, SourcePath: $relativePath',
      );
    } catch (e, st) {
      _logService.logError('Error during device location process.', e, st);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text(
              'אירעה שגיאה באיתור ההתקן. פרטים נוספים ביומן התוכנה.',
            ),
            backgroundColor: Colors.red,
          ),
        );
      }
    } finally {
      if (mounted) {
        setState(() => _isLoading = false);
      }
    }
  }

  Future<void> _changeDeviceSerial() async {
    setState(() {
      _isChangingSerial = true;
      _serialChangeError = null;
    });
    final db = ref.read(databaseProvider);
    final oldSerial = _serialController.text;
    // The new serial must be free before the drive is touched.
    var newSerial = _generateRandomSerial();
    for (var i = 0; i < 10; i++) {
      if (await db.getDeviceBySerial(newSerial) == null) break;
      newSerial = _generateRandomSerial();
    }
    if (await db.getDeviceBySerial(newSerial) != null) {
      if (mounted) {
        setState(() => _isChangingSerial = false);
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('לא נמצא מספר סידורי פנוי. נסה שוב.'),
            backgroundColor: Colors.red,
          ),
        );
      }
      return;
    }
    var driveChanged = false;
    _logService.logUserActivity(
      'Admin initiating auto-change of device serial at $_mountPath to new random serial: $newSerial',
    );
    try {
      final resultMessage = await ref
          .read(deviceServiceProvider)
          .changeVolumeSerialNumber(_mountPath!, newSerial);
      driveChanged = true;
      _serialController.text = newSerial;
      if (widget.device != null) {
        // updateDevice uses replace(), so every column must be sent or it
        // is reset to its default.
        await ref
            .read(databaseProvider)
            .updateDevice(
              DevicesCompanion(
                id: drift.Value(widget.device!.id),
                serialNumber: drift.Value(newSerial),
                userId: drift.Value(_selectedUserId ?? widget.device!.userId),
                sourcePath: drift.Value(_sourcePathController.text),
                isDisabled: drift.Value(widget.device!.isDisabled),
                restrictSourcePath: drift.Value(
                  widget.device!.restrictSourcePath,
                ),
              ),
            );
        _logService.logUserActivity(
          'Database updated automatically with new serial for existing device ID: ${widget.device!.id}',
        );
      }
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              'המספר הוחלף בהצלחה ל-$newSerial.\n$resultMessage\n(נתק וחבר את ההתקן)',
            ),
            backgroundColor: Colors.green,
            duration: const Duration(seconds: 5),
          ),
        );
      }
    } catch (e, st) {
      _logService.logError(
        'Failed to auto-change serial number for device at $_mountPath.',
        e,
        st,
      );
      if (mounted) {
        setState(() {
          _serialChangeError = driveChanged
              ? 'המספר הסידורי של הכונן הוחלף מ-$oldSerial ל-$newSerial, '
                    'אבל עדכון הרשומה במערכת נכשל. יש לעדכן ידנית את ההתקן '
                    'למספר $newSerial.'
              : serialChangeFailureMessage(
                  e,
                  runningAsAdmin: isRunningAsAdmin(),
                );
        });
      }
    } finally {
      if (mounted) {
        setState(() => _isChangingSerial = false);
      }
    }
  }

  /// The other device that already has this serial, with the name of the
  /// user it is tied to. Null when the serial is free.
  Future<({Device device, String? userName})?> _serialOwner(
    String serialNumber,
  ) async {
    final db = ref.read(databaseProvider);
    final existing = await db.getDeviceBySerial(serialNumber);
    if (existing == null || existing.id == widget.device?.id) return null;
    String? userName;
    for (final user in await db.getAllUsers()) {
      if (user.id == existing.userId) userName = user.name;
    }
    return (device: existing, userName: userName);
  }

  /// Tells the admin who holds the serial and offers to delete that device,
  /// which frees the serial for this save. True when it was deleted.
  Future<bool> _offerToFreeSerial(
    ({Device device, String? userName}) owner,
  ) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('המספר הסידורי כבר בשימוש'),
        content: Text(
          '${serialAlreadyTakenMessage(owner.userName)}\n\n'
          'למחוק את ההתקן הקיים ולהגדיר אותו כאן?',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('ביטול'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('מחק את ההתקן הקיים והמשך'),
          ),
        ],
      ),
    );
    if (confirmed != true) return false;
    await ref.read(databaseProvider).deleteDevice(owner.device.id);
    _logService.logUserActivity(
      'Admin deleted device ID ${owner.device.id} (serial '
      '${owner.device.serialNumber}, user: ${owner.userName}) to free the '
      'serial for another device.',
    );
    return true;
  }

  Future<void> _saveDevice() async {
    if (_formKey.currentState!.validate()) {
      final serialNumber = normalizeSerialNumber(_serialController.text);
      final owner = await _serialOwner(serialNumber);
      if (owner != null) {
        if (!mounted || !await _offerToFreeSerial(owner)) return;
      }
      // updateDevice uses replace(), so edits must send every column.
      final companion = DevicesCompanion(
        serialNumber: drift.Value(serialNumber),
        sourcePath: drift.Value(_sourcePathController.text),
        userId: drift.Value(_selectedUserId!),
        isDisabled: drift.Value(_isDisabled),
        restrictSourcePath: drift.Value(_restrictSourcePath),
      );
      try {
        if (widget.device == null) {
          final newDeviceId = await ref
              .read(databaseProvider)
              .insertDevice(companion);
          _logService.logUserActivity(
            'Admin added new device: $serialNumber (ID: $newDeviceId), assigned to user ID: $_selectedUserId, SourcePath: ${_sourcePathController.text}',
          );
        } else {
          await ref
              .read(databaseProvider)
              .updateDevice(
                companion.copyWith(id: drift.Value(widget.device!.id)),
              );
          _logService.logUserActivity(
            'Admin updated device: ${widget.device!.serialNumber} (ID: ${widget.device!.id}) to $serialNumber, assigned to user ID: $_selectedUserId, SourcePath: ${_sourcePathController.text}',
          );
        }
        if (mounted) {
          Navigator.of(context).pop();
        }
      } catch (e, st) {
        _logService.logError('Failed to save device: $serialNumber', e, st);
        if (mounted) {
          String errorMessage = 'שגיאה בשמירת ההתקן. פרטים נוספים ביומן.';
          if (e.toString().contains(
            'UNIQUE constraint failed: devices.serial_number',
          )) {
            final owner = await _serialOwner(serialNumber);
            errorMessage = owner == null
                ? 'המספר הסידורי שהוזן כבר קיים במערכת.'
                : serialAlreadyTakenMessage(owner.userName);
          }
          if (!mounted) return;
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text(errorMessage), backgroundColor: Colors.red),
          );
        }
      }
    } else {
      _logService.logWarning(
        'Attempted to save device with invalid form data.',
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final usersAsync = ref.watch(allUsersProvider);
    return AlertDialog(
      title: Text(widget.device == null ? 'הוספת התקן חדש' : 'עריכת התקן'),
      content: Form(
        key: _formKey,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              ElevatedButton.icon(
                icon: const Icon(Icons.drive_folder_upload_outlined),
                label: Text(
                  _isLoading ? "נא המתן..." : "אתר התקן ובחר תיקיית מקור",
                ),
                style: ElevatedButton.styleFrom(
                  minimumSize: const Size(double.infinity, 48),
                ),
                onPressed: _isLoading ? null : _locateDevice,
              ),
              const SizedBox(height: 16),
              TextFormField(
                controller: _serialController,
                decoration: const InputDecoration(
                  labelText: 'מספר סידורי',
                  border: OutlineInputBorder(),
                ),
                validator: (v) {
                  if (v == null || v.isEmpty) return 'שדה חובה';
                  final sanitized = v.replaceAll('-', '');
                  if (!RegExp(
                    r'^[0-9A-Fa-f]{8}$',
                    caseSensitive: false,
                  ).hasMatch(sanitized)) {
                    return 'פורמט לא תקין (8 תווים הקסדצימליים)';
                  }
                  return null;
                },
              ),
              if (Platform.isWindows && _mountPath != null)
                Padding(
                  padding: const EdgeInsets.only(top: 12.0),
                  child: FilledButton.tonalIcon(
                    icon: _isChangingSerial
                        ? const SizedBox(
                            width: 16,
                            height: 16,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.auto_fix_high),
                    label: const Text("החלף מספר סידורי בהתקן"),
                    style: FilledButton.styleFrom(
                      minimumSize: const Size(double.infinity, 48),
                      backgroundColor: Colors.orange.shade100,
                      foregroundColor: Colors.brown,
                    ),
                    onPressed: _isChangingSerial ? null : _changeDeviceSerial,
                  ),
                ),
              if (_serialChangeError case final message?)
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Semantics(
                    liveRegion: true,
                    child: Text(
                      message,
                      style: TextStyle(
                        color: Theme.of(context).colorScheme.error,
                      ),
                    ),
                  ),
                ),
              const SizedBox(height: 16),
              TextFormField(
                controller: _sourcePathController,
                decoration: const InputDecoration(
                  labelText: 'נתיב מקור (יחסית לכונן)',
                  hintText: 'לדוגמה: records (או ריק לשורש)',
                  border: OutlineInputBorder(),
                ),
                textAlign: TextAlign.start,
              ),
              const SizedBox(height: 16),
              SwitchListTile(
                title: const Text('הגבל ניווט והעלאה לתיקיית המקור'),
                subtitle: const Text(
                  'כבוי: תיקיית המקור היא רק ברירת מחדל ואפשר לנווט בכל ההתקן',
                ),
                value: _restrictSourcePath,
                onChanged: (v) => setState(() => _restrictSourcePath = v),
              ),
              SwitchListTile(
                title: const Text('השהה התקן'),
                subtitle: const Text('התקן מושהה לא יזוהה בכניסה'),
                value: _isDisabled,
                onChanged: (v) => setState(() => _isDisabled = v),
              ),
              const SizedBox(height: 16),
              usersAsync.when(
                data: (users) => DropdownButtonFormField<int>(
                  initialValue: _selectedUserId,
                  hint: const Text('בחר משתמש לשיוך'),
                  decoration: const InputDecoration(
                    border: OutlineInputBorder(),
                    labelText: 'משתמש משוייך',
                  ),
                  items: users
                      .map(
                        (u) =>
                            DropdownMenuItem(value: u.id, child: Text(u.name)),
                      )
                      .toList(),
                  onChanged: (id) {
                    setState(() => _selectedUserId = id);
                    final selectedUser = users.firstWhere((u) => u.id == id);
                    _logService.logInfo(
                      'Admin selected user ${selectedUser.name} (ID: $id) for device association.',
                    );
                  },
                  validator: (id) => id == null ? 'שדה חובה' : null,
                ),
                loading: () => const CircularProgressIndicator(),
                error: (e, st) {
                  _logService.logError(
                    'Error loading users for device dialog',
                    e,
                    st,
                  );
                  return Text("Error: $e");
                },
              ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () {
            _logService.logUserActivity('Admin cancelled device dialog.');
            Navigator.of(context).pop();
          },
          child: const Text('ביטול'),
        ),
        FilledButton(onPressed: _saveDevice, child: const Text('שמירה')),
      ],
    );
  }
}

/// Message for a serial number that already belongs to a device.
String serialAlreadyTakenMessage(String? userName) {
  final who = (userName == null || userName.trim().isEmpty)
      ? 'משתמש אחר'
      : 'המשתמש $userName';
  return 'המספר הסידורי כבר מזוהה במערכת עם $who. '
      'מחק אותו תחילה ואז הגדר מחדש כאן.';
}

/// Keep support instructions specific to the known cause; don't show raw
/// process output or claim that every VolumeID failure is due to elevation.
String serialChangeFailureMessage(
  Object error, {
  required bool runningAsAdmin,
}) {
  if (error is VolumeIdNotFoundException) {
    return 'לא נמצא Volumeid.exe. הורד את VolumeID מאתר Microsoft Sysinternals '
        'והצב את Volumeid.exe לצד kol_hashiurim.exe או בתיקייה שנמצאת ב-PATH.';
  }
  final reason = error is VolumeIdProcessException ? error.reason : null;
  if (reason == VolumeIdFailureReason.licenseNotAccepted) {
    return 'לפני השימוש הראשון ב-VolumeID יש לעיין בתנאי הרישיון של '
        'Microsoft Sysinternals. תחת אותו חשבון Windows שמריץ את תוכנת הניהול, '
        'הפעל בעצמך את Volumeid.exe שהתקנת, בלי לציין כונן או מספר סידורי. '
        'עיין בתנאים שמוצגים ואשר אותם רק אם אתה מסכים. לאחר מכן נסה שוב. '
        'התוכנה אינה מאשרת את התנאים בשמך.';
  }
  if (reason == VolumeIdFailureReason.writeFailed ||
      (reason == VolumeIdFailureReason.accessDenied && runningAsAdmin)) {
    return 'VolumeID לא הצליח לעדכן את המספר הסידורי בכונן. '
        'בדוק שההתקן מחובר ואינו מוגן מפני כתיבה. פרטים ביומן.';
  }
  if (reason == VolumeIdFailureReason.elevationRequired || !runningAsAdmin) {
    return 'שינוי מספר סידורי דורש הרשאות מנהל. לחץ לחיצה ימנית על סמל '
        'התוכנה במגש המערכת ובחר "יציאה". לאחר מכן לחץ לחיצה ימנית על '
        'קיצור הדרך של תוכנת הניהול ובחר "הפעל כמנהל".';
  }
  return 'שינוי המספר הסידורי נכשל. בדוק שההתקן מחובר וחפש פרטים ביומן.';
}
