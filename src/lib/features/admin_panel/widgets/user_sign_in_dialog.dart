import 'package:flutter/material.dart';
import 'package:kol_hashiurim/core/database/database.dart';
import 'package:kol_hashiurim/services/password_verifier.dart';

class UserSignInDialog extends StatefulWidget {
  const UserSignInDialog({
    super.key,
    required this.user,
    required this.database,
    required this.username,
  });

  final User user;
  final AppDatabase database;
  final String? username;

  @override
  State<UserSignInDialog> createState() => _UserSignInDialogState();
}

class _UserSignInDialogState extends State<UserSignInDialog> {
  final _form = GlobalKey<FormState>();
  final _password = TextEditingController();
  late final _username = TextEditingController(text: widget.username);
  late SignInMethod _method = widget.user.signInMethod;
  late bool _disabled = widget.user.isDisabled;
  bool _saving = false;
  String? _error;

  @override
  void dispose() {
    _username.dispose();
    _password.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    if (_saving || !_form.currentState!.validate()) return;
    setState(() {
      _error = null;
      _saving = true;
    });
    try {
      final setPassword =
          _method != SignInMethod.deviceOnly && _password.text.isNotEmpty;
      final verifier = setPassword
          ? await createPasswordVerifier(_password.text)
          : null;
      await widget.database.saveUserSignInSettings(
        userId: widget.user.id,
        method: _method,
        disabled: _disabled,
        username: _username.text,
        passwordVerifier: verifier,
      );
      if (mounted) Navigator.of(context).pop();
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _saving = false;
        _error = error is StateError
            ? 'ההגדרות לא נשמרו. יש להזין סיסמה.'
            : 'ההגדרות לא נשמרו. ודא ששם הכניסה פנוי ונסה שוב.';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final needsPassword = _method != SignInMethod.deviceOnly;
    return PopScope(
      canPop: !_saving,
      child: AlertDialog(
        title: Text('התחברות של ${widget.user.name}'),
        content: Form(
          key: _form,
          child: SizedBox(
            width: 420,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  DropdownButtonFormField<SignInMethod>(
                    initialValue: _method,
                    decoration: const InputDecoration(
                      labelText: 'שיטת התחברות',
                    ),
                    items: const [
                      DropdownMenuItem(
                        value: SignInMethod.deviceOnly,
                        child: Text('התקן מורשה בלבד'),
                      ),
                      DropdownMenuItem(
                        value: SignInMethod.passwordOnly,
                        child: Text('שם משתמש וסיסמה'),
                      ),
                      DropdownMenuItem(
                        value: SignInMethod.passwordAndDevice,
                        child: Text('סיסמה והתקן מורשה'),
                      ),
                    ],
                    onChanged: _saving
                        ? null
                        : (value) {
                            if (value != null) setState(() => _method = value);
                          },
                  ),
                  if (needsPassword) ...[
                    const SizedBox(height: 12),
                    TextFormField(
                      controller: _username,
                      enabled: !_saving,
                      decoration: const InputDecoration(labelText: 'שם כניסה'),
                      validator: (value) =>
                          value == null ||
                              value.trim().isEmpty ||
                              value.length > 128
                          ? 'יש להזין שם כניסה באורך של עד 128 תווים.'
                          : null,
                    ),
                    const SizedBox(height: 12),
                    TextFormField(
                      controller: _password,
                      enabled: !_saving,
                      obscureText: true,
                      autocorrect: false,
                      enableSuggestions: false,
                      decoration: InputDecoration(
                        labelText: widget.username == null
                            ? 'סיסמה'
                            : 'סיסמה חדשה (אופציונלי)',
                      ),
                      validator: (value) {
                        final password = value ?? '';
                        if (password.isEmpty && widget.username != null) {
                          return null;
                        }
                        if (password.runes.length < 4 ||
                            password.length > 1024) {
                          return 'הסיסמה צריכה להכיל לפחות 4 תווים.';
                        }
                        return null;
                      },
                    ),
                  ],
                  CheckboxListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('השהיית החשבון'),
                    value: _disabled,
                    onChanged: _saving
                        ? null
                        : (value) => setState(() => _disabled = value ?? false),
                  ),
                  if (_saving) const LinearProgressIndicator(),
                  if (_error case final error?)
                    Text(
                      error,
                      style: TextStyle(
                        color: Theme.of(context).colorScheme.error,
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: _saving ? null : () => Navigator.of(context).pop(),
            child: const Text('ביטול'),
          ),
          FilledButton(
            onPressed: _saving ? null : _save,
            child: const Text('שמירה'),
          ),
        ],
      ),
    );
  }
}
