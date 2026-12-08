import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:kol_hashiurim/features/waiting_room/waiting_room_providers.dart';
import 'package:kol_hashiurim/features/waiting_room/waiting_room_review_screen.dart';

class WaitingRoomSettingsCard extends ConsumerStatefulWidget {
  const WaitingRoomSettingsCard({super.key});

  @override
  ConsumerState<WaitingRoomSettingsCard> createState() =>
      _WaitingRoomSettingsCardState();
}

class _WaitingRoomSettingsCardState
    extends ConsumerState<WaitingRoomSettingsCard> {
  bool _saving = false;

  Future<void> _save(
    bool enabled, {
    String? password,
    bool clear = false,
  }) async {
    setState(() => _saving = true);
    try {
      await ref
          .read(waitingRoomRepositoryProvider)
          .saveSettings(
            enabled: enabled,
            reviewerPassword: password,
            clearReviewerPassword: clear,
          );
      if (mounted) ref.invalidate(waitingRoomAvailabilityProvider);
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('לא ניתן לשמור את הגדרות חדר ההמתנה.')),
        );
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _changePassword(bool enabled) async {
    final password = await showDialog<String>(
      context: context,
      builder: (_) => const _ReviewerPasswordDialog(),
    );
    if (password != null && mounted) await _save(enabled, password: password);
  }

  @override
  Widget build(BuildContext context) {
    final value = ref.watch(waitingRoomAvailabilityProvider).valueOrNull;
    final senderReady = ref.watch(waitingRoomSenderBuilderProvider) != null;
    return Card(
      child: Column(
        children: [
          ListTile(
            leading: const Icon(Icons.inbox_outlined),
            title: const Text('חדר המתנה'),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => Navigator.of(context).push(
              MaterialPageRoute<void>(
                builder: (_) => const WaitingRoomReviewScreen(),
              ),
            ),
          ),
          SwitchListTile(
            title: const Text('אפשר שליחת בקשות לחדר ההמתנה'),
            subtitle: senderReady
                ? null
                : const Text('כפתור ההגשה דורש את אשף השליחה.'),
            value: value?.enabled ?? false,
            onChanged: _saving || value == null
                ? null
                : (enabled) => _save(enabled),
          ),
          ListTile(
            title: const Text('סיסמת מנהל משנה'),
            subtitle: const Text('מאפשרת טיפול בבקשות בלבד.'),
            onTap: _saving || value == null
                ? null
                : () => _changePassword(value.enabled),
            trailing: value?.reviewerEnabled == true
                ? IconButton(
                    tooltip: 'בטל כניסה למנהל משנה',
                    icon: const Icon(Icons.lock_reset),
                    onPressed: _saving
                        ? null
                        : () => _save(value!.enabled, clear: true),
                  )
                : const Icon(Icons.password),
          ),
          if (_saving) const LinearProgressIndicator(),
        ],
      ),
    );
  }
}

class _ReviewerPasswordDialog extends StatefulWidget {
  const _ReviewerPasswordDialog();

  @override
  State<_ReviewerPasswordDialog> createState() =>
      _ReviewerPasswordDialogState();
}

class _ReviewerPasswordDialogState extends State<_ReviewerPasswordDialog> {
  final _form = GlobalKey<FormState>();
  final _password = TextEditingController();

  @override
  void dispose() {
    _password.dispose();
    super.dispose();
  }

  void _submit() {
    if (_form.currentState!.validate()) {
      Navigator.of(context).pop(_password.text);
    }
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('סיסמת מנהל משנה'),
      content: Form(
        key: _form,
        child: TextFormField(
          autofocus: true,
          controller: _password,
          obscureText: true,
          autocorrect: false,
          enableSuggestions: false,
          decoration: const InputDecoration(labelText: 'סיסמה חדשה'),
          validator: (value) =>
              (value ?? '').runes.length < 4 || (value ?? '').length > 1024
              ? 'יש לבחור סיסמה באורך של 4 תווים לפחות.'
              : null,
          onFieldSubmitted: (_) => _submit(),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('ביטול'),
        ),
        FilledButton(onPressed: _submit, child: const Text('שמירה')),
      ],
    );
  }
}
