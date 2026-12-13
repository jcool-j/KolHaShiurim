import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:just_audio/just_audio.dart';
import 'package:path/path.dart' as p;
import 'package:kol_hashiurim/utils/duration_probe.dart';
import 'package:kol_hashiurim/utils/wav_utils.dart';

Duration _clampSeek(Duration d) => d < Duration.zero ? Duration.zero : d;

String _formatDuration(Duration d) {
  String two(int v) => v.toString().padLeft(2, '0');
  final hours = d.inHours;
  final minutes = d.inMinutes.remainder(60);
  final seconds = d.inSeconds.remainder(60);
  return hours > 0
      ? '$hours:${two(minutes)}:${two(seconds)}'
      : '${two(minutes)}:${two(seconds)}';
}

/// Audio preview with play, pause, seek and playback speed. WAV files are
/// normally played through a clean temp copy so they show their real length.
class PreviewPlayer extends StatefulWidget {
  const PreviewPlayer({
    super.key,
    required this.file,
    this.onDuration,
    this.readOnlyFile = false,
    this.beforeOpenFile,
    this.onPlaybackFailure,
  });

  final File file;

  /// Play the original without preparing a temporary WAV or probing duration
  /// in a subprocess. Show a playback error if the original cannot be played.
  final bool readOnlyFile;

  /// Optional final path validation immediately before passing the file to
  /// the player. A failed check must not open the path.
  final Future<bool> Function()? beforeOpenFile;

  /// Reports a diagnostic category without including the file path.
  final ValueChanged<String>? onPlaybackFailure;

  /// Called with the real length of the file once it is known.
  final ValueChanged<Duration?>? onDuration;

  @override
  State<PreviewPlayer> createState() => _PreviewPlayerState();
}

class _PreviewPlayerState extends State<PreviewPlayer> {
  final AudioPlayer _player = AudioPlayer();
  File? _tempFile;
  Duration? _wavDuration;
  Duration? _probedDuration;
  StreamSubscription<Duration?>? _durationSub;
  StreamSubscription<PlayerException>? _errorSub;
  int _loadId = 0;
  double _speed = 1.0;
  String? _error;
  bool _ready = false;

  @override
  void initState() {
    super.initState();
    _errorSub = _player.errorStream.listen(_showPlaybackError);
    unawaited(_load());
  }

  String _decoderDiagnostic(int code, String? message) {
    // Keep the native source of the failure, not the platform message, which
    // may contain a path. HRESULT stays signed for comparison with WinRT.
    final origin = switch (message) {
      String value when value.startsWith('MediaFailed: ') => ' [MediaFailed]',
      String value when value.startsWith('ItemFailed: ') => ' [ItemFailed]',
      _ => '',
    };
    return 'decoder error ($code)$origin';
  }

  void _showPlaybackError(Object failure) {
    if (!mounted || _error != null) return;
    widget.onPlaybackFailure?.call(switch (failure) {
      PlayerException(:final code, :final message) => _decoderDiagnostic(
        code,
        message,
      ),
      TimeoutException() => 'timed out waiting for the decoder',
      String() => failure,
      _ => failure.runtimeType.toString(),
    });
    setState(() => _error = 'לא ניתן לנגן את הקובץ');
    if (widget.readOnlyFile) {
      unawaited(_player.stop().catchError((Object _) {}));
    }
  }

  Future<void> _runControl(Future<void> Function() action) async {
    try {
      await action();
    } catch (error) {
      _showPlaybackError(error);
    }
  }

  @override
  void didUpdateWidget(covariant PreviewPlayer oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.file.path != widget.file.path ||
        oldWidget.readOnlyFile != widget.readOnlyFile) {
      unawaited(_load());
    }
  }

  Future<void> _clearTemp() async {
    final temp = _tempFile;
    _tempFile = null;
    if (temp != null) {
      try {
        if (await temp.exists()) await temp.delete();
      } catch (_) {
        // Temp copy cleanup is best effort.
      }
    }
  }

  Future<void> _load() async {
    final loadId = ++_loadId;
    final file = widget.file;
    final readOnly = widget.readOnlyFile;
    _ready = false;
    _error = null;
    try {
      await _player.stop();
      if (!mounted || loadId != _loadId) return;
      await _clearTemp();
      if (!mounted || loadId != _loadId) return;
      _wavDuration = null;
      _probedDuration = null;
      await _durationSub?.cancel();
      if (!mounted || loadId != _loadId) return;
      // The player can learn the length after the file is loaded: report it.
      _durationSub = _player.durationStream.listen((d) {
        if (d != null && d > Duration.zero && mounted && loadId == _loadId) {
          widget.onDuration?.call(_wavDuration ?? d);
        }
      });
      var path = file.path;
      if (!readOnly && p.extension(path).toLowerCase() == '.wav') {
        final info = await readWavInfo(file);
        if (!mounted || loadId != _loadId) return;
        if (info != null) {
          _wavDuration = info.duration;
          final temp = File(
            p.join(
              Directory.systemTemp.path,
              'kol_hashiurim_wizard_${DateTime.now().microsecondsSinceEpoch}.wav',
            ),
          );
          if (await writeCanonicalWavCopy(file, temp, info)) {
            if (!mounted || loadId != _loadId) {
              await temp.delete();
              return;
            }
            _tempFile = temp;
            path = temp.path;
          }
        }
      }
      final beforeOpenFile = widget.beforeOpenFile;
      if (beforeOpenFile != null && !await beforeOpenFile()) {
        if (loadId == _loadId) _showPlaybackError('access check failed');
        return;
      }
      if (!mounted || loadId != _loadId) return;
      final opening = _player.setFilePath(path);
      final loaded = await (readOnly
          ? opening.timeout(const Duration(seconds: 15))
          : opening);
      if (!mounted || loadId != _loadId || _error != null) return;
      final playbackError = _player.playbackEvent.errorCode;
      if (playbackError != null) {
        _showPlaybackError(
          _decoderDiagnostic(playbackError, _player.playbackEvent.errorMessage),
        );
        return;
      }
      await _player.setSpeed(_speed);
      if (!mounted || loadId != _loadId || _error != null) return;
      var known = _wavDuration ?? loaded;
      if (!readOnly && (known == null || known <= Duration.zero)) {
        // The player gave no length (common for MP3 without a length header
        // and for some recorder files). Ask ffmpeg, so end-trim still works.
        known = await probeAudioDuration(file);
        if (!mounted || loadId != _loadId) return;
        _probedDuration = known;
      }
      widget.onDuration?.call(known);
      if (mounted && _error == null) setState(() => _ready = true);
    } catch (error) {
      if (loadId == _loadId) _showPlaybackError(error);
    }
  }

  Future<void> _releasePlayer() async {
    // just_audio 0.10.5 takes its platform lock inside dispose(). Stop the
    // active decoder before disposal so the transition can take that lock.
    try {
      await _player.stop();
    } finally {
      try {
        await _player.dispose();
      } finally {
        await _clearTemp();
      }
    }
  }

  @override
  void dispose() {
    ++_loadId;
    unawaited(_durationSub?.cancel());
    unawaited(_errorSub?.cancel());
    unawaited(_releasePlayer().catchError((Object _) {}));
    super.dispose();
  }

  static const _speeds = [0.75, 1.0, 1.25, 1.5, 2.0];

  void _setSpeed(double speed) {
    setState(() => _speed = speed);
    unawaited(_runControl(() => _player.setSpeed(speed)));
  }

  @override
  Widget build(BuildContext context) {
    if (_error != null) {
      return Text(_error!);
    }
    if (!_ready) return const Text('טוען את קובץ השמע…');
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        StreamBuilder<Duration?>(
          stream: _player.durationStream,
          builder: (context, durationSnapshot) {
            final total =
                _wavDuration ?? durationSnapshot.data ?? _probedDuration;
            return StreamBuilder<Duration>(
              stream: _player.positionStream,
              builder: (context, positionSnapshot) {
                final position = positionSnapshot.data ?? Duration.zero;
                final totalMs = (total?.inMilliseconds ?? 0).toDouble();
                final value = totalMs <= 0
                    ? 0.0
                    : position.inMilliseconds.clamp(0, totalMs).toDouble();
                return Row(
                  children: [
                    Text(_formatDuration(position)),
                    Expanded(
                      child: Slider(
                        value: value,
                        max: totalMs <= 0 ? 1.0 : totalMs,
                        onChanged: totalMs <= 0
                            ? null
                            : (v) => _runControl(
                                () => _player.seek(
                                  Duration(milliseconds: v.round()),
                                ),
                              ),
                      ),
                    ),
                    Text(total == null ? '--:--' : _formatDuration(total)),
                  ],
                );
              },
            );
          },
        ),
        Wrap(
          alignment: WrapAlignment.center,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            IconButton(
              icon: const Icon(Icons.replay_10),
              tooltip: 'אחורה 10 שניות',
              onPressed: () => _runControl(
                () => _player.seek(
                  _clampSeek(_player.position - const Duration(seconds: 10)),
                ),
              ),
            ),
            StreamBuilder<PlayerState>(
              stream: _player.playerStateStream,
              builder: (context, snapshot) {
                final completed =
                    snapshot.data?.processingState == ProcessingState.completed;
                final playing = (snapshot.data?.playing ?? false) && !completed;
                return IconButton(
                  iconSize: 40,
                  icon: Icon(playing ? Icons.pause_circle : Icons.play_circle),
                  tooltip: playing ? 'השהה' : 'נגן',
                  onPressed: () => _runControl(() async {
                    if (playing) {
                      await _player.pause();
                    } else {
                      final beforeOpenFile = widget.beforeOpenFile;
                      if (beforeOpenFile != null && !await beforeOpenFile()) {
                        _showPlaybackError('access check failed');
                        return;
                      }
                      if (!mounted) return;
                      if (completed) {
                        await _player.pause();
                        await _player.seek(Duration.zero);
                      }
                      if (mounted) await _player.play();
                    }
                  }),
                );
              },
            ),
            if (widget.readOnlyFile)
              IconButton(
                icon: const Icon(Icons.stop_circle_outlined),
                tooltip: 'עצור',
                // Reset without unloading/reopening the source on resume.
                onPressed: () => _runControl(() async {
                  await _player.pause();
                  await _player.seek(Duration.zero);
                }),
              ),
            IconButton(
              icon: const Icon(Icons.forward_10),
              tooltip: 'קדימה 10 שניות',
              onPressed: () => _runControl(
                () => _player.seek(
                  _player.position + const Duration(seconds: 10),
                ),
              ),
            ),
            const SizedBox(width: 16),
            const Text('מהירות:'),
            const SizedBox(width: 8),
            // A DropdownButton pushes a route, which intentionally closes a
            // managed preview on navigation away. This menu stays in place.
            if (widget.readOnlyFile)
              MenuAnchor(
                alignmentOffset: const Offset(0, 4),
                menuChildren: [
                  for (final speed in _speeds)
                    MenuItemButton(
                      onPressed: () => _setSpeed(speed),
                      child: Text('${speed}x'),
                    ),
                ],
                builder: (context, controller, child) => TextButton.icon(
                  onPressed: () => controller.isOpen
                      ? controller.close()
                      : controller.open(),
                  icon: const Icon(Icons.arrow_drop_down),
                  label: Text('${_speed}x'),
                ),
              )
            else
              DropdownButton<double>(
                value: _speed,
                items: _speeds
                    .map(
                      (s) => DropdownMenuItem<double>(
                        value: s,
                        child: Text('${s}x'),
                      ),
                    )
                    .toList(),
                onChanged: (speed) {
                  if (speed != null) _setSpeed(speed);
                },
              ),
          ],
        ),
      ],
    );
  }
}
