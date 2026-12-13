import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:kol_hashiurim/core/providers/providers.dart';
import 'package:kol_hashiurim/services/password_verifier.dart';

/// Lock screen shown instead of the admin panel while an admin password is
/// set and the admin has not unlocked this session yet (#11).
class AdminLockScreen extends ConsumerStatefulWidget {
  const AdminLockScreen({super.key});

  @override
  ConsumerState<AdminLockScreen> createState() => _AdminLockScreenState();
}

class _AdminLockScreenState extends ConsumerState<AdminLockScreen> {
  final _controller = TextEditingController();
  bool _checking = false;
  bool _wrongPassword = false;
  String? _lockMessage;
  int _failedAttempts = 0;
  DateTime? _lockedUntil;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  Future<void> _unlock() async {
    final password = _controller.text;
    if (password.isEmpty || _checking) return;
    final lockedUntil = _lockedUntil;
    if (lockedUntil != null && DateTime.now().isBefore(lockedUntil)) {
      final seconds = lockedUntil.difference(DateTime.now()).inSeconds + 1;
      setState(
        () => _lockMessage = 'יותר מדי ניסיונות. נסה שוב בעוד $seconds שניות.',
      );
      return;
    }
    setState(() {
      _checking = true;
      _wrongPassword = false;
      _lockMessage = null;
    });
    final generation = ref.read(adminSessionGenerationProvider);
    final verifier = (await ref.read(databaseProvider).getAppSettings())
        .adminPasswordVerifier;
    final matches = await matchesPasswordVerifier(password, verifier);
    if (!mounted) return;
    if (generation != ref.read(adminSessionGenerationProvider)) {
      setState(() => _checking = false);
      return;
    }
    if (matches) {
      _failedAttempts = 0;
      ref.read(adminUnlockedProvider.notifier).state = true;
    } else {
      _failedAttempts++;
      if (_failedAttempts >= 5) {
        // After 5 wrong tries wait 10 seconds, doubling on each further
        // failure up to 5 minutes.
        final extra = _failedAttempts - 5;
        final wait = (10 * (1 << (extra > 5 ? 5 : extra))).clamp(10, 300);
        _lockedUntil = DateTime.now().add(Duration(seconds: wait));
      }
      setState(() {
        _checking = false;
        _wrongPassword = true;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 360),
        child: Card(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Icon(Icons.lock_outline, size: 48),
                const SizedBox(height: 16),
                Text(
                  'פאנל הניהול נעול',
                  style: Theme.of(context).textTheme.titleLarge,
                ),
                const SizedBox(height: 8),
                const Text('הזן את סיסמת הניהול כדי להמשיך'),
                const SizedBox(height: 16),
                TextField(
                  controller: _controller,
                  obscureText: true,
                  autofocus: true,
                  onSubmitted: (_) => _unlock(),
                  decoration: InputDecoration(
                    labelText: 'סיסמת ניהול',
                    errorText:
                        _lockMessage ?? (_wrongPassword ? 'סיסמה שגויה' : null),
                  ),
                ),
                const SizedBox(height: 16),
                SizedBox(
                  width: double.infinity,
                  child: FilledButton(
                    onPressed: _checking ? null : _unlock,
                    child: _checking
                        ? const SizedBox(
                            width: 20,
                            height: 20,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Text('פתיחה'),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
