import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

final managerDialogsProvider = Provider<ManagerDialogs>(
  (_) => ManagerDialogs(),
);

/// Manager popups live above the admin page, even when that page locks.
class ManagerDialogs extends NavigatorObserver {
  final _dialogs = <PopupRoute<dynamic>>[];

  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) {
    if (route is! PopupRoute<dynamic>) return;
    _dialogs.add(route);
    route.completed.whenComplete(() => _dialogs.remove(route));
  }

  Future<void> dismissAll() async {
    final open = _dialogs.reversed.toList();
    for (final route in open) {
      // Remove active popups without a dismissal animation or a confirm result.
      if (route.isActive) navigator?.removeRoute(route);
    }
    // Already-popped dialogs can still have an overlay while animating out.
    await Future.wait(open.map((route) => route.completed));
  }
}
