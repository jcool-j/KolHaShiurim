import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' as drift;
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:kol_hashiurim/core/database/database.dart';
import 'package:kol_hashiurim/core/providers/providers.dart';
import 'package:kol_hashiurim/features/admin_panel/widgets/manager_reset_dialog.dart';
import 'package:kol_hashiurim/services/password_verifier.dart';
import 'package:kol_hashiurim/utils/safe_subfolder.dart';

class SettingsTab extends ConsumerWidget {
  const SettingsTab({super.key});
  Future<void> _backupSettings(BuildContext context, WidgetRef ref) async {
    final logService = ref.read(logServiceProvider);
    logService.logUserActivity('Admin initiated settings backup.');
    final scaffoldMessenger = ScaffoldMessenger.of(context);
    try {
      final db = ref.read(databaseProvider);
      final users = await db.select(db.users).get();
      final devices = await db.select(db.devices).get();
      final rabbis = await db.select(db.rabbis).get();
      final permissions = await db.select(db.userRabbiPermissions).get();
      final credentials = await db.select(db.userCredentials).get();
      final settings = await db.getAppSettings();
      final waitingRoomRequests = await db.select(db.waitingRoomRequests).get();
      final waitingRoomSettings = await db.select(db.waitingRoomSettings).get();
      final transfers = await db.select(db.transfers).get();
      final backupData = {
        'version': 3,
        'timestamp': DateTime.now().toIso8601String(),
        'users': users.map((u) => u.toJson()).toList(),
        'devices': devices.map((d) => d.toJson()).toList(),
        'rabbis': rabbis.map((r) => r.toJson()).toList(),
        'userRabbiPermissions': permissions.map((p) => p.toJson()).toList(),
        'userCredentials': credentials.map((c) => c.toJson()).toList(),
        'appSettings': settings.toJson(),
        'waitingRoomRequests': waitingRoomRequests
            .map((r) => r.toJson())
            .toList(),
        'waitingRoomSettings': waitingRoomSettings
            .map((w) => w.toJson())
            .toList(),
        'transfers': transfers.map((t) => t.toJson()).toList(),
      };
      final jsonString = const JsonEncoder.withIndent('  ').convert(backupData);
      final fileName =
          'torah_shiurim_backup_${DateTime.now().toIso8601String().split('T').first}.json';
      final result = await FilePicker.platform.saveFile(
        dialogTitle: 'שמור קובץ גיבוי',
        fileName: fileName,
        type: FileType.custom,
        allowedExtensions: ['json'],
      );
      if (result != null) {
        final file = File(result);
        await file.writeAsString(jsonString);
        logService.logInfo('Settings backup saved to: $result');
        if (context.mounted) {
          scaffoldMessenger.showSnackBar(
            SnackBar(
              content: Text('הגיבוי נשמר בהצלחה: $result'),
              backgroundColor: Colors.green,
            ),
          );
        }
      } else {
        logService.logInfo(
          'Settings backup was cancelled or no file selected.',
        );
        if (context.mounted) {
          scaffoldMessenger.showSnackBar(
            const SnackBar(
              content: Text('גיבוי בוטל או לא נבחר קובץ.'),
              backgroundColor: Colors.orange,
            ),
          );
        }
      }
    } catch (e, st) {
      logService.logError('Failed to backup settings', e, st);
      if (context.mounted) {
        scaffoldMessenger.showSnackBar(
          SnackBar(
            content: Text('שגיאה ביצירת הגיבוי: $e'),
            backgroundColor: Colors.red,
          ),
        );
      }
    }
  }

  // drift's toJson writes DateTime as epoch milliseconds by default, but accept
  // ISO strings too.
  static DateTime _parseDate(Object? value) => value is int
      ? DateTime.fromMillisecondsSinceEpoch(value)
      : DateTime.parse(value as String);

  Future<void> _restoreSettings(BuildContext context, WidgetRef ref) async {
    final logService = ref.read(logServiceProvider);
    logService.logUserActivity('Admin initiated settings restore.');
    final scaffoldMessenger = ScaffoldMessenger.of(context);
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('אזהרה: שחזור הגדרות'),
        content: const Text(
          'פעולה זו תמחק את כל המשתמשים, ההתקנים, הרבנים וההרשאות הנוכחיים ותחליף אותם בנתונים מקובץ הגיבוי.\n\nהאם אתה בטוח שברצונך להמשיך?',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('ביטול'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: Theme.of(context).colorScheme.error,
            ),
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('אני מאשר, המשך'),
          ),
        ],
      ),
    );
    if (confirmed != true) {
      logService.logInfo(
        'Settings restore was cancelled by user at confirmation dialog.',
      );
      return;
    }
    try {
      final result = await FilePicker.platform.pickFiles(
        type: FileType.custom,
        allowedExtensions: ['json'],
      );
      if (result == null || result.files.single.path == null) {
        logService.logInfo('Settings restore file picker was cancelled.');
        return;
      }
      final file = File(result.files.single.path!);
      final jsonString = await file.readAsString();
      final backupData = jsonDecode(jsonString);
      final db = ref.read(databaseProvider);
      await db.transaction(() async {
        logService.logInfo("Starting database restore transaction.");
        // Older backups (version 2) do not hold waiting-room requests or
        // transfers. For those, keep the current rows and re-link them to the
        // restored rabbis/users by matching name, so nothing points at a
        // wrong rabbi or user afterwards.
        final backupHasRequests = backupData['waitingRoomRequests'] is List;
        final backupHasTransfers = backupData['transfers'] is List;
        final currentRabbis = await db.select(db.rabbis).get();
        final currentUsers = await db.select(db.users).get();
        final requestsToRestore = backupHasRequests
            ? (backupData['waitingRoomRequests'] as List)
                  .cast<Map<String, dynamic>>()
            : (await db.select(db.waitingRoomRequests).get())
                  .map((r) => r.toJson())
                  .toList();
        final transfersToRestore = backupHasTransfers
            ? (backupData['transfers'] as List).cast<Map<String, dynamic>>()
            : (await db.select(db.transfers).get())
                  .map((t) => t.toJson())
                  .toList();
        await db.delete(db.waitingRoomRequests).go();
        await db.delete(db.transfers).go();
        await db.delete(db.userRabbiPermissions).go();
        await db.delete(db.devices).go();
        await db.delete(db.rabbis).go();
        await db.delete(db.userCredentials).go();
        await db.delete(db.users).go();
        logService.logInfo(
          "Cleared all users, devices, rabbis, and permissions.",
        );
        final settingsMap = backupData['appSettings'] as Map<String, dynamic>;
        await db.updateAppSettings(
          AppSettingsCompanion(
            convertToMp3: drift.Value(settingsMap['convertToMp3']),
            mp3Bitrate: drift.Value(settingsMap['mp3Bitrate']),
            allowDocuments: drift.Value(
              settingsMap['allowDocuments'] as bool? ?? false,
            ),
          ),
        );
        logService.logInfo("Restored app settings.");
        final oldNewRabbiIdMap = <int, int>{};
        final rabbisList = backupData['rabbis'] as List;
        for (final rabbiMap in rabbisList) {
          final oldId = rabbiMap['id'] as int;
          final newId = await db
              .into(db.rabbis)
              .insert(
                RabbisCompanion.insert(
                  name: rabbiMap['name'],
                  targetPath: rabbiMap['targetPath'],
                ),
              );
          oldNewRabbiIdMap[oldId] = newId;
        }
        logService.logInfo("Restored ${rabbisList.length} rabbis.");
        final oldNewUserIdMap = <int, int>{};
        final usersList = backupData['users'] as List;
        for (final userMap in usersList) {
          final oldId = userMap['id'] as int;
          final signInMethod = userMap['signInMethod'] as String?;
          final newId = await db
              .into(db.users)
              .insert(
                UsersCompanion.insert(
                  name: userMap['name'],
                  additionalInfo: drift.Value(userMap['additionalInfo']),
                  signInMethod: drift.Value(
                    signInMethod == null
                        ? SignInMethod.deviceOnly
                        : SignInMethod.values.byName(signInMethod),
                  ),
                  isDisabled: drift.Value(
                    userMap['isDisabled'] as bool? ?? false,
                  ),
                ),
              );
          oldNewUserIdMap[oldId] = newId;
        }
        logService.logInfo("Restored ${oldNewUserIdMap.length} users.");
        final credentialsList = backupData['userCredentials'] as List?;
        if (credentialsList != null) {
          var restoredCredentials = 0;
          for (final credMap in credentialsList) {
            final oldUserId = credMap['userId'] as int;
            final newUserId = oldNewUserIdMap[oldUserId];
            if (newUserId != null) {
              await db
                  .into(db.userCredentials)
                  .insert(
                    UserCredentialsCompanion.insert(
                      userId: drift.Value(newUserId),
                      username: credMap['username'] as String,
                      passwordVerifier: credMap['passwordVerifier'] as String,
                    ),
                  );
              restoredCredentials++;
            }
          }
          logService.logInfo("Restored $restoredCredentials credentials.");
        }
        final devicesList = backupData['devices'] as List;
        for (final deviceMap in devicesList) {
          final oldUserId = deviceMap['userId'] as int;
          final newUserId = oldNewUserIdMap[oldUserId];
          if (newUserId != null) {
            await db
                .into(db.devices)
                .insert(
                  DevicesCompanion.insert(
                    userId: newUserId,
                    serialNumber: deviceMap['serialNumber'] ?? '',
                    sourcePath: deviceMap['sourcePath'] ?? '',
                    isDisabled: drift.Value(
                      deviceMap['isDisabled'] as bool? ?? false,
                    ),
                    restrictSourcePath: drift.Value(
                      deviceMap['restrictSourcePath'] as bool? ?? true,
                    ),
                  ),
                );
          }
        }
        logService.logInfo("Restored devices.");
        final permissionsList = backupData['userRabbiPermissions'] as List;
        for (final permMap in permissionsList) {
          final oldUserId = permMap['userId'] as int;
          final oldRabbiId = permMap['rabbiId'] as int;
          final newUserId = oldNewUserIdMap[oldUserId];
          final newRabbiId = oldNewRabbiIdMap[oldRabbiId];
          if (newUserId != null && newRabbiId != null) {
            await db
                .into(db.userRabbiPermissions)
                .insert(
                  UserRabbiPermissionsCompanion.insert(
                    userId: newUserId,
                    rabbiId: newRabbiId,
                    specificPath: drift.Value(
                      _cleanBackupSubfolders(permMap['specificPath']),
                    ),
                    canManageFiles: drift.Value(
                      permMap['canManageFiles'] as bool? ?? false,
                    ),
                  ),
                );
          }
        }
        logService.logInfo("Restored permissions.");
        final waitingRoomSettingsList =
            backupData['waitingRoomSettings'] as List?;
        if (waitingRoomSettingsList != null &&
            waitingRoomSettingsList.isNotEmpty) {
          final wrMap = waitingRoomSettingsList.first as Map<String, dynamic>;
          await db
              .into(db.waitingRoomSettings)
              .insertOnConflictUpdate(
                WaitingRoomSettingsCompanion(
                  id: drift.Value(wrMap['id'] as int? ?? 1),
                  enabled: drift.Value(wrMap['enabled'] as bool? ?? false),
                  reviewerPasswordVerifier: drift.Value(
                    wrMap['reviewerPasswordVerifier'] as String?,
                  ),
                ),
              );
          logService.logInfo("Restored waiting room settings.");
        }
        // Maps an old rabbi id to the restored one. For old-format backups the
        // old id is a current id, so match the current rabbi by name and path.
        int? mapRabbi(int oldId) {
          if (backupHasRequests) return oldNewRabbiIdMap[oldId];
          final old = currentRabbis.where((r) => r.id == oldId).firstOrNull;
          if (old == null) return null;
          final match = (backupData['rabbis'] as List)
              .where(
                (r) =>
                    r['name'] == old.name && r['targetPath'] == old.targetPath,
              )
              .firstOrNull;
          return match == null ? null : oldNewRabbiIdMap[match['id'] as int];
        }

        int? mapUser(int oldId) {
          if (backupHasTransfers) return oldNewUserIdMap[oldId];
          final old = currentUsers.where((u) => u.id == oldId).firstOrNull;
          if (old == null) return null;
          final match = (backupData['users'] as List)
              .where((u) => u['name'] == old.name)
              .firstOrNull;
          return match == null ? null : oldNewUserIdMap[match['id'] as int];
        }

        var restoredRequests = 0;
        for (final reqMap in requestsToRestore) {
          final newRabbiId = mapRabbi(reqMap['rabbiId'] as int);
          if (newRabbiId == null) continue;
          await db
              .into(db.waitingRoomRequests)
              .insert(
                WaitingRoomRequestsCompanion.insert(
                  rabbiId: newRabbiId,
                  relativeTarget: drift.Value(
                    reqMap['relativeTarget'] as String?,
                  ),
                  fileName: reqMap['fileName'] as String,
                  stagedName: reqMap['stagedName'] as String,
                  senderNote: drift.Value(reqMap['senderNote'] as String?),
                  status: drift.Value(
                    WaitingRoomStatus.values.byName(reqMap['status'] as String),
                  ),
                  createdAt: _parseDate(reqMap['createdAt']),
                  decidedAt: drift.Value(
                    reqMap['decidedAt'] == null
                        ? null
                        : _parseDate(reqMap['decidedAt']),
                  ),
                  publishedPath: drift.Value(
                    reqMap['publishedPath'] as String?,
                  ),
                ),
              );
          restoredRequests++;
        }
        logService.logInfo("Restored $restoredRequests waiting room requests.");
        var restoredTransfers = 0;
        for (final trMap in transfersToRestore) {
          final newUserId = mapUser(trMap['userId'] as int);
          if (newUserId == null) continue;
          await db
              .into(db.transfers)
              .insert(
                TransfersCompanion.insert(
                  userId: newUserId,
                  sourceFile: trMap['sourceFile'] as String,
                  destinationFile: trMap['destinationFile'] as String,
                  timestamp: _parseDate(trMap['timestamp']),
                ),
              );
          restoredTransfers++;
        }
        logService.logInfo("Restored $restoredTransfers transfers.");
      });
      logService.logUserActivity(
        'Settings successfully restored from ${file.path}.',
      );
      if (context.mounted) {
        scaffoldMessenger.showSnackBar(
          const SnackBar(
            content: Text('ההגדרות שוחזרו בהצלחה. הנתונים מתרעננים.'),
            backgroundColor: Colors.green,
          ),
        );
      }
    } catch (e, st) {
      logService.logError('Failed to restore settings', e, st);
      if (context.mounted) {
        scaffoldMessenger.showSnackBar(
          SnackBar(
            content: Text('שגיאה בשחזור ההגדרות: $e'),
            backgroundColor: Colors.red,
          ),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final settingsAsync = ref.watch(appSettingsProvider);
    final logService = ref.read(logServiceProvider);
    return Scaffold(
      body: settingsAsync.when(
        data: (settings) {
          return ListView(
            padding: const EdgeInsets.all(16),
            children: [
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(16.0),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'הגדרות המרה ל-MP3',
                        style: Theme.of(context).textTheme.titleLarge,
                      ),
                      const Divider(height: 24),
                      SwitchListTile(
                        title: const Text('המר קבצים ל-MP3 בעת ההעתקה'),
                        subtitle: const Text(
                          'הפעלה תגרום להמרת כל קובץ שמע לפורמט MP3. נעשה שימוש ב-ffmpeg הארוז בתוכנה.',
                        ),
                        value: settings.convertToMp3,
                        onChanged: (value) async {
                          try {
                            await ref
                                .read(databaseProvider)
                                .updateAppSettings(
                                  AppSettingsCompanion(
                                    convertToMp3: drift.Value(value),
                                  ),
                                );
                            logService.logUserActivity(
                              'Admin changed "Convert to MP3" setting to: $value.',
                            );
                          } catch (e, st) {
                            logService.logError(
                              'Failed to update "Convert to MP3" setting',
                              e,
                              st,
                            );
                            if (context.mounted) {
                              ScaffoldMessenger.of(context).showSnackBar(
                                SnackBar(
                                  content: Text('שגיאה בעדכון הגדרה: $e'),
                                ),
                              );
                            }
                          }
                        },
                      ),
                      SwitchListTile(
                        title: const Text('אפשר העלאת מסמכים'),
                        subtitle: const Text(
                          'כשמופעל, סייר הקבצים מציע גם מסמכים (PDF, Word, Excel, טקסט) ולא רק קובצי שמע.',
                        ),
                        value: settings.allowDocuments,
                        onChanged: (value) async {
                          try {
                            await ref
                                .read(databaseProvider)
                                .updateAppSettings(
                                  AppSettingsCompanion(
                                    allowDocuments: drift.Value(value),
                                  ),
                                );
                            logService.logUserActivity(
                              'Admin changed "Allow documents" setting to: $value.',
                            );
                          } catch (e, st) {
                            logService.logError(
                              'Failed to update "Allow documents" setting',
                              e,
                              st,
                            );
                            if (context.mounted) {
                              ScaffoldMessenger.of(context).showSnackBar(
                                SnackBar(
                                  content: Text('שגיאה בעדכון הגדרה: $e'),
                                ),
                              );
                            }
                          }
                        },
                      ),
                      ListTile(
                        leading: const Icon(Icons.lock_reset_outlined),
                        title: const Text('שנה סיסמת ניהול'),
                        subtitle: Text(
                          settings.adminPasswordVerifier == null
                              ? 'לא הוגדרה סיסמה. פאנל הניהול פתוח לכל.'
                              : 'סיסמת ניהול מוגדרת. פאנל הניהול נעול עד להזנתה.',
                        ),
                        onTap: () => _showAdminPasswordDialog(
                          context,
                          ref,
                          hasPassword: settings.adminPasswordVerifier != null,
                        ),
                      ),
                      const SizedBox(height: 16),
                      // The bitrate is a stored preference used whenever MP3
                      // conversion runs, so it stays editable even while
                      // conversion is off (#42).
                      DropdownButtonFormField<int>(
                        initialValue: settings.mp3Bitrate,
                        decoration: const InputDecoration(
                          labelText: 'איכות (Bitrate)',
                          helperText: 'חל רק כשמופעלת המרה ל-MP3',
                          border: OutlineInputBorder(),
                        ),
                        items: const [
                          DropdownMenuItem(
                            value: 32,
                            child: Text('נמוכה מאוד (32kbps)'),
                          ),
                          DropdownMenuItem(
                            value: 64,
                            child: Text('נמוכה (64kbps)'),
                          ),
                          DropdownMenuItem(
                            value: 128,
                            child: Text('בינונית (128kbps)'),
                          ),
                          DropdownMenuItem(
                            value: 192,
                            child: Text('גבוהה (192kbps)'),
                          ),
                          DropdownMenuItem(
                            value: 256,
                            child: Text('גבוהה מאוד (256kbps)'),
                          ),
                          DropdownMenuItem(
                            value: 320,
                            child: Text('מעולה (320kbps)'),
                          ),
                        ],
                        onChanged: (value) async {
                          if (value != null) {
                            try {
                              await ref
                                  .read(databaseProvider)
                                  .updateAppSettings(
                                    AppSettingsCompanion(
                                      mp3Bitrate: drift.Value(value),
                                    ),
                                  );
                              logService.logUserActivity(
                                'Admin changed MP3 bitrate setting to: ${value}kbps.',
                              );
                            } catch (e, st) {
                              logService.logError(
                                'Failed to update MP3 bitrate setting',
                                e,
                                st,
                              );
                              if (context.mounted) {
                                ScaffoldMessenger.of(context).showSnackBar(
                                  SnackBar(
                                    content: Text('שגיאה בעדכון הגדרה: $e'),
                                  ),
                                );
                              }
                            }
                          }
                        },
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 16),
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(16.0),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'גיבוי ושחזור',
                        style: Theme.of(context).textTheme.titleLarge,
                      ),
                      const Divider(height: 24),
                      ListTile(
                        leading: const Icon(Icons.backup_outlined),
                        title: const Text('גיבוי הגדרות והרשאות'),
                        subtitle: const Text(
                          'שמור את כלל הגדרות המערכת לקובץ גיבוי.',
                        ),
                        onTap: () => _backupSettings(context, ref),
                      ),
                      const SizedBox(height: 8),
                      ListTile(
                        leading: Icon(
                          Icons.restore_page_outlined,
                          color: Theme.of(context).colorScheme.error,
                        ),
                        title: Text(
                          'שחזור הגדרות מקובץ',
                          style: TextStyle(
                            color: Theme.of(context).colorScheme.error,
                          ),
                        ),
                        subtitle: Text(
                          'פעולה זו תחליף את כל ההגדרות הנוכחיות.',
                          style: TextStyle(
                            color: Theme.of(context).colorScheme.error,
                          ),
                        ),
                        onTap: () => _restoreSettings(context, ref),
                      ),
                      ManagerResetTile(
                        verifier: settings.adminPasswordVerifier,
                      ),
                    ],
                  ),
                ),
              ),
            ],
          );
        },
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (e, st) {
          logService.logError('Error loading app settings', e, st);
          return Center(child: Text('Error loading settings: $e'));
        },
      ),
    );
  }
}

Future<void> _showAdminPasswordDialog(
  BuildContext context,
  WidgetRef ref, {
  required bool hasPassword,
}) async {
  await showDialog<void>(
    context: context,
    builder: (context) => _AdminPasswordDialog(hasPassword: hasPassword),
  );
}

class _AdminPasswordDialog extends StatefulWidget {
  const _AdminPasswordDialog({required this.hasPassword});
  final bool hasPassword;

  @override
  State<_AdminPasswordDialog> createState() => _AdminPasswordDialogState();
}

class _AdminPasswordDialogState extends State<_AdminPasswordDialog> {
  final _currentController = TextEditingController();
  final _newController = TextEditingController();
  final _confirmController = TextEditingController();
  bool _saving = false;
  String? _error;

  @override
  void dispose() {
    _currentController.dispose();
    _newController.dispose();
    _confirmController.dispose();
    super.dispose();
  }

  Future<void> _save(WidgetRef ref) async {
    final newPassword = _newController.text;
    if (newPassword != _confirmController.text) {
      setState(() => _error = 'הסיסמאות החדשות אינן תואמות');
      return;
    }
    if (!widget.hasPassword && newPassword.isEmpty) {
      Navigator.of(context).pop();
      return;
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    final db = ref.read(databaseProvider);
    final logService = ref.read(logServiceProvider);
    try {
      if (widget.hasPassword) {
        final verifier = (await db.getAppSettings()).adminPasswordVerifier;
        final matches = await matchesPasswordVerifier(
          _currentController.text,
          verifier,
        );
        if (!matches) {
          setState(() {
            _saving = false;
            _error = 'הסיסמה הנוכחית שגויה';
          });
          return;
        }
      }
      if (newPassword.isEmpty) {
        await db.updateAppSettings(
          const AppSettingsCompanion(adminPasswordVerifier: drift.Value(null)),
        );
        logService.logUserActivity('Admin removed the admin password.');
      } else {
        final verifier = await createPasswordVerifier(newPassword);
        await db.updateAppSettings(
          AppSettingsCompanion(adminPasswordVerifier: drift.Value(verifier)),
        );
        logService.logUserActivity('Admin changed the admin password.');
      }
      if (mounted) Navigator.of(context).pop();
    } catch (e, st) {
      logService.logError('Failed to update admin password', e, st);
      setState(() {
        _saving = false;
        _error = 'שגיאה בשמירת הסיסמה: $e';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return Consumer(
      builder: (context, ref, _) => AlertDialog(
        title: const Text('שנה סיסמת ניהול'),
        content: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 360),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (widget.hasPassword) ...[
                TextField(
                  controller: _currentController,
                  obscureText: true,
                  autofocus: true,
                  decoration: const InputDecoration(labelText: 'סיסמה נוכחית'),
                ),
                const SizedBox(height: 12),
              ],
              TextField(
                controller: _newController,
                obscureText: true,
                autofocus: !widget.hasPassword,
                decoration: InputDecoration(
                  labelText: 'סיסמה חדשה',
                  helperText: widget.hasPassword
                      ? 'השאר ריק כדי להסיר את סיסמת הניהול'
                      : null,
                ),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: _confirmController,
                obscureText: true,
                decoration: const InputDecoration(
                  labelText: 'אישור סיסמה חדשה',
                ),
                onSubmitted: (_) => _save(ref),
              ),
              if (_error != null) ...[
                const SizedBox(height: 12),
                Text(
                  _error!,
                  style: TextStyle(color: Theme.of(context).colorScheme.error),
                ),
              ],
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: _saving ? null : () => Navigator.of(context).pop(),
            child: const Text('ביטול'),
          ),
          FilledButton(
            onPressed: _saving ? null : () => _save(ref),
            child: _saving
                ? const SizedBox(
                    width: 20,
                    height: 20,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Text('שמירה'),
          ),
        ],
      ),
    );
  }
}

/// Drops subfolders from a backup that could leave the rabbi's folder.
String? _cleanBackupSubfolders(Object? raw) {
  if (raw is! String || raw.isEmpty) return null;
  try {
    final decoded = json.decode(raw);
    if (decoded is List) {
      final cleaned = <String>[];
      for (final item in decoded) {
        if (item is! String) continue;
        final value = cleanSubfolder(item);
        if (value != null && value.isNotEmpty) cleaned.add(value);
      }
      return json.encode(cleaned);
    }
  } catch (_) {
    // Legacy plain-text value: handled below.
  }
  final value = cleanSubfolder(raw);
  return value ?? json.encode(<String>[]);
}
