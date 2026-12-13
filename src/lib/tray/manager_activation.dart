import 'package:flutter/services.dart';

const managerActivationChannel = MethodChannel(
  'kol_hashiurim/manager_activation',
);

void listenForManagerActivation(Future<void> Function() restore) {
  managerActivationChannel.setMethodCallHandler((call) async {
    if (call.method != 'restore') throw MissingPluginException(call.method);
    await restore();
  });
}
