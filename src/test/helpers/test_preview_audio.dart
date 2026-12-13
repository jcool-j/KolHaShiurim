import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

/// Fake only the native audio channels; keep the real Flutter preview widget
/// and just_audio lifecycle in the test, without opening audio hardware.
class TestPreviewAudio {
  TestPreviewAudio() {
    _messenger.setMockMethodCallHandler(_main, (call) async {
      if (call.method == 'disposeAllPlayers') return <String, Object?>{};
      final id = (call.arguments as Map)['id'] as String;
      if (call.method == 'disposePlayer') {
        disposed.add(id);
      } else if (call.method == 'init') {
        _setUpPlayer(id);
      }
      return <String, Object?>{};
    });
    _messenger.setMockMethodCallHandler(_audioSession, (_) async => null);
  }

  static const _main = MethodChannel('com.ryanheise.just_audio.methods');
  static const _audioSession = MethodChannel('com.ryanheise.audio_session');
  static const _codec = StandardMethodCodec();
  final _messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final opened = <Uri>[];
  final disposed = <String>[];
  final controls = <String>[];
  final _playerChannels = <MethodChannel>[];
  bool failLoad = false;
  bool failDecoderWhileOpening = false;
  String? latestPlayerId;

  void _setUpPlayer(String id) {
    latestPlayerId = id;
    final methods = MethodChannel('com.ryanheise.just_audio.methods.$id');
    final events = MethodChannel('com.ryanheise.just_audio.events.$id');
    final data = MethodChannel('com.ryanheise.just_audio.data.$id');
    _playerChannels.addAll([methods, events, data]);
    for (final channel in [events, data]) {
      _messenger.setMockMethodCallHandler(channel, (_) async => null);
    }
    _messenger.setMockMethodCallHandler(methods, (call) async {
      if (call.method == 'load') {
        final args = call.arguments as Map;
        final audioSource = args['audioSource'] as Map;
        final children = audioSource['children'] as List;
        opened.add(Uri.parse((children.single as Map)['uri'] as String));
        if (failLoad) {
          throw PlatformException(code: 'load_error');
        }
        Future<void> sendEvent(Map<String, Object?> event) =>
            _messenger.handlePlatformMessage(
              events.name,
              _codec.encodeSuccessEnvelope(event),
              (_) {},
            );
        await sendEvent(<String, Object?>{
          'processingState': failDecoderWhileOpening ? 1 : 3,
          'updateTime': DateTime.now().millisecondsSinceEpoch,
          'updatePosition': 0,
          'bufferedPosition': 12000000,
          'duration': 12000000,
          'currentIndex': 0,
        });
        if (failDecoderWhileOpening) {
          await sendEvent(<String, Object?>{
            'processingState': 3,
            'updateTime': DateTime.now().millisecondsSinceEpoch,
            'updatePosition': 0,
            'bufferedPosition': 0,
            'currentIndex': 0,
            'errorCode': -1,
            'errorMessage': 'MediaFailed: fixture-only path detail',
          });
          return <String, Object?>{};
        }
        return <String, Object?>{'duration': 12000000};
      }
      if (['play', 'pause', 'seek', 'setSpeed'].contains(call.method)) {
        controls.add(call.method);
      }
      return <String, Object?>{};
    });
  }

  void tearDown() {
    for (final channel in [_main, _audioSession, ..._playerChannels]) {
      _messenger.setMockMethodCallHandler(channel, null);
    }
  }
}
