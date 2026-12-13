import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:kol_hashiurim/core/app_mode.dart';
import 'package:kol_hashiurim/core/database/manager_data_reset.dart';
import 'package:kol_hashiurim/core/database/uploader_reset_guard.dart';
import 'package:kol_hashiurim/core/providers/providers.dart';

final managerResetAvailableProvider = Provider<bool>((_) => Platform.isWindows);

class ManagerResetTile extends ConsumerWidget {
  const ManagerResetTile({super.key, required this.verifier});

  final String? verifier;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (!ref.watch(managerResetAvailableProvider) ||
        ref.watch(appModeProvider) != AppMode.manager ||
        !ref.watch(authStateProvider).isAdmin ||
        (verifier != null && !ref.watch(adminUnlockedProvider))) {
      return const SizedBox.shrink();
    }
    return ListTile(
      leading: Icon(
        Icons.restart_alt,
        color: Theme.of(context).colorScheme.error,
      ),
      title: const Text('איפוס נתוני התוכנה'),
      subtitle: const Text('התחלה מחדש לאחר שמירת גיבוי מקומי לשחזור.'),
      onTap: () {
        final container = ProviderScope.containerOf(context, listen: false);
        showDialog<void>(
          context: context,
          barrierDismissible: false,
          builder: (_) => _ManagerResetDialog(container: container),
        );
      },
    );
  }
}

class _ManagerResetDialog extends StatefulWidget {
  const _ManagerResetDialog({required this.container});

  final ProviderContainer container;

  @override
  State<_ManagerResetDialog> createState() => _ManagerResetDialogState();
}

class _ManagerResetDialogState extends State<_ManagerResetDialog> {
  bool _busy = false;
  String? _result;

  Future<void> _reset() async {
    if (_busy || _result != null) return;
    setState(() => _busy = true);
    final container = widget.container;
    final log = container.read(logServiceProvider);
    String result;
    try {
      final reset = await ManagerDataReset.forWindows(
        container.read(databaseProvider),
        withoutWindowsUploader,
      );
      final backup = await reset.run(
        confirmed: true,
        mayReset: (verifier) =>
            mounted &&
            container.read(appModeProvider) == AppMode.manager &&
            container.read(authStateProvider).isAdmin &&
            (verifier == null || container.read(adminUnlockedProvider)),
      );
      container.read(adminUnlockedProvider.notifier).state = false;
      log.logUserActivity('Manager app data reset completed.');
      result =
          'האיפוס הושלם. אפשר להגדיר את התוכנה מחדש.\n\n'
          'גיבוי לשחזור נשמר כאן:\n${backup!.path}';
    } on UploaderResetBlocked {
      result =
          'לא ניתן לאפס כל עוד תוכנת ההעלאה פועלת או שאין גישה לבדוק זאת. '
          'סגרו אותה לגמרי ונסו שוב.';
    } on ManagerResetUnauthorized {
      result = 'האיפוס בוטל. יש לפתוח מחדש את ממשק הניהול כדי לבצע איפוס.';
    } catch (error, stack) {
      log.logError('Manager app data reset failed.', error, stack);
      final backup = error is ManagerResetFailed ? error.completeBackup : null;
      result =
          'האיפוס לא בוצע. נתוני התוכנה לא הוחלפו. '
          'פרטים על התקלה נמצאים ביומן.';
      if (backup != null) result += '\n\nגיבוי מלא נשמר כאן:\n${backup.path}';
    }
    if (!mounted) return;
    setState(() {
      _busy = false;
      _result = result;
    });
  }

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: !_busy,
    child: AlertDialog(
      scrollable: true,
      title: const Text('לאפס את נתוני התוכנה?'),
      content: _busy
          ? const Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                CircularProgressIndicator(),
                SizedBox(height: 16),
                Text('שומר גיבוי ומאפס. אין לסגור את התוכנה.'),
              ],
            )
          : SelectableText(
              _result ??
                  'האיפוס ימחק מהתוכנה את המשתמשים, הסיסמאות, ההתקנים, '
                      'הרבנים, ההרשאות, היסטוריית ההעברות והגדרות הניהול '
                      'וחדר ההמתנה, כולל רשימת הבקשות.\n\n'
                      'לפני האיפוס יישמר גיבוי מקומי של המסד והקבצים '
                      'המשויכים לבקשות בחדר ההמתנה. ההקלטות המקוריות, '
                      'הקבצים בחדר ההמתנה, השיעורים בתיקיות היעד, '
                      'גיבויים קיימים ויומן הפעולות יישארו במקומם.\n\n'
                      'יש לסגור את תוכנת ההעלאה לפני שממשיכים.',
            ),
      actions: [
        TextButton(
          onPressed: _busy ? null : () => Navigator.of(context).pop(),
          child: Text(_result == null ? 'ביטול' : 'סגור'),
        ),
        if (_result == null)
          FilledButton(
            onPressed: _busy ? null : _reset,
            child: const Text('גבה ואפס'),
          ),
      ],
    ),
  );
}
