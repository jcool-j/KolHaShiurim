import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:kol_hashiurim/core/providers/providers.dart';
import 'package:kol_hashiurim/features/waiting_room/waiting_room_providers.dart';
import 'package:kol_hashiurim/services/uploader_sign_in.dart';
import 'package:kol_hashiurim/tray/window_actions.dart';

class ScanScreen extends ConsumerStatefulWidget {
  const ScanScreen({super.key});

  @override
  ConsumerState<ScanScreen> createState() => _ScanScreenState();
}

class _ScanScreenState extends ConsumerState<ScanScreen> {
  final _form = GlobalKey<FormState>();
  final _username = TextEditingController();
  final _password = TextEditingController();
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _username.dispose();
    _password.dispose();
    super.dispose();
  }

  Future<void> _signIn({required bool withPassword}) async {
    if (_busy || (withPassword && !_form.currentState!.validate())) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    String? error;
    try {
      final auth = ref.read(authStateProvider.notifier);
      if (withPassword) {
        final result = await auth.signInWithPassword(
          _username.text,
          _password.text,
        );
        error = switch (result) {
          PasswordSignInStatus.signedIn => null,
          PasswordSignInStatus.invalidCredentials =>
            'לא ניתן להתחבר. בדוק את שם המשתמש והסיסמה. '
            'אם הפרטים נכונים, ייתכן שהחשבון הושהה. פנה למנהל המערכת.',
          PasswordSignInStatus.registeredDeviceRequired =>
            'חבר את ההתקן המורשה המשויך לחשבון ונסה שוב.',
          PasswordSignInStatus.deviceScanFailed =>
            'סריקת ההתקנים נכשלה או נתקעה. נסה שוב, ואם זה חוזר, נתק וחבר את ההתקן.',
        };
      } else if (!await auth.openUploadScreenForConnectedDevice()) {
        error = ref.read(deviceServiceProvider).lastScanFailed
            ? 'סריקת ההתקנים נכשלה או נתקעה. נסה שוב, ואם זה חוזר, נתק וחבר את ההתקן.'
            : 'לא נמצא התקן מורשה לכניסה באופן זה.';
      }
    } catch (_) {
      error = 'הכניסה נכשלה. נסה שוב.';
    }
    if (!mounted) return;
    if (withPassword) _password.clear();
    setState(() {
      _busy = false;
      _error = error;
    });
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final waitingRoom = ref.watch(waitingRoomAvailabilityProvider).valueOrNull;
    final senderRegistered =
        ref.watch(waitingRoomSenderBuilderProvider) != null;
    return Scaffold(
      appBar: AppBar(
        title: const Text('העלאת שיעורים'),
        actions: [
          if (waitingRoom?.reviewerEnabled == true)
            IconButton(
              tooltip: 'טיפול בבקשות',
              icon: const Icon(Icons.inbox_outlined),
              onPressed: _busy
                  ? null
                  : () => context.push(waitingRoomReviewPath),
            ),
          IconButton(
            onPressed: WindowActions.exitUploader,
            icon: const Icon(Icons.close),
            tooltip: 'סגור',
          ),
        ],
      ),
      body: Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(24),
          child: SizedBox(
            width: 420,
            child: Form(
              key: _form,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text('התחברות להעלאה', style: theme.textTheme.headlineSmall),
                  const SizedBox(height: 24),
                  TextFormField(
                    controller: _username,
                    enabled: !_busy,
                    textInputAction: TextInputAction.next,
                    decoration: const InputDecoration(labelText: 'שם משתמש'),
                    validator: (value) => value == null || value.trim().isEmpty
                        ? 'יש להזין שם משתמש.'
                        : null,
                  ),
                  const SizedBox(height: 12),
                  TextFormField(
                    controller: _password,
                    enabled: !_busy,
                    obscureText: true,
                    autocorrect: false,
                    enableSuggestions: false,
                    textInputAction: TextInputAction.done,
                    decoration: const InputDecoration(labelText: 'סיסמה'),
                    validator: (value) => value == null || value.isEmpty
                        ? 'יש להזין סיסמה.'
                        : null,
                    onFieldSubmitted: (_) => _signIn(withPassword: true),
                  ),
                  const SizedBox(height: 20),
                  FilledButton(
                    onPressed: _busy ? null : () => _signIn(withPassword: true),
                    child: const Text('התחבר עם שם משתמש וסיסמה'),
                  ),
                  const SizedBox(height: 12),
                  OutlinedButton.icon(
                    onPressed: _busy
                        ? null
                        : () => _signIn(withPassword: false),
                    icon: const Icon(Icons.usb),
                    label: const Text('זהה התקן מורשה'),
                  ),
                  if (senderRegistered && waitingRoom?.enabled == true) ...[
                    const SizedBox(height: 12),
                    OutlinedButton.icon(
                      onPressed: _busy
                          ? null
                          : () => context.push(waitingRoomSubmitPath),
                      icon: const Icon(Icons.inbox_outlined),
                      label: const Text('שלח שיעור לחדר ההמתנה'),
                    ),
                  ],
                  if (_busy) ...[
                    const SizedBox(height: 16),
                    const LinearProgressIndicator(),
                  ],
                  if (_error case final error?) ...[
                    const SizedBox(height: 12),
                    Semantics(
                      liveRegion: true,
                      child: Text(
                        error,
                        style: TextStyle(color: theme.colorScheme.error),
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
