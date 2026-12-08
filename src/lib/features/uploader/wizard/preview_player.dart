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
/// played through a clean temp copy so they show their real length.
class PreviewPlayer extends StatefulWidget {
  const PreviewPlayer({super.key, required this.file, this.onDuration});

  final File file;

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
  int _loadId = 0;
  double _speed = 1.0;
  String? _error;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  @override
  void didUpdateWidget(covariant PreviewPlayer oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.file.path != widget.file.path) {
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
    try {
      await _player.stop();
      await _clearTemp();
      _wavDuration = null;
      _probedDuration = null;
      await _durationSub?.cancel();
      // The player can learn the length after the file is loaded: report it.
      _durationSub = _player.durationStream.listen((d) {
        if (d != null && d > Duration.zero && loadId == _loadId) {
          widget.onDuration?.call(_wavDuration ?? d);
        }
      });
      var path = widget.file.path;
      if (p.extension(path).toLowerCase() == '.wav') {
        final info = await readWavInfo(widget.file);
        if (info != null) {
          _wavDuration = info.duration;
          final temp = File(
            p.join(
              Directory.systemTemp.path,
              'kol_hashiurim_wizard_${DateTime.now().microsecondsSinceEpoch}.wav',
            ),
          );
          if (await writeCanonicalWavCopy(widget.file, temp, info)) {
            _tempFile = temp;
            path = temp.path;
          }
        }
      }
      final loaded = await _player.setFilePath(path);
      await _player.setSpeed(_speed);
      var known = _wavDuration ?? loaded;
      if (known == null || known <= Duration.zero) {
        // The player gave no length (common for MP3 without a length header
        // and for some recorder files). Ask ffmpeg, so end-trim still works.
        known = await probeAudioDuration(widget.file);
        if (loadId != _loadId) return;
        _probedDuration = known;
      }
      widget.onDuration?.call(known);
      if (mounted) setState(() => _error = null);
    } catch (e) {
      if (mounted) setState(() => _error = 'לא ניתן לנגן את הקובץ');
    }
  }

  @override
  void dispose() {
    unawaited(_durationSub?.cancel());
    unawaited(_player.dispose());
    unawaited(_clearTemp());
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (_error != null) {
      return Text(_error!);
    }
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
                            : (v) => _player.seek(
                                Duration(milliseconds: v.round()),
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
        Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            IconButton(
              icon: const Icon(Icons.replay_10),
              tooltip: 'אחורה 10 שניות',
              onPressed: () => _player.seek(
                _clampSeek(_player.position - const Duration(seconds: 10)),
              ),
            ),
            StreamBuilder<PlayerState>(
              stream: _player.playerStateStream,
              builder: (context, snapshot) {
                final playing = snapshot.data?.playing ?? false;
                return IconButton(
                  iconSize: 40,
                  icon: Icon(playing ? Icons.pause_circle : Icons.play_circle),
                  tooltip: playing ? 'השהה' : 'נגן',
                  onPressed: playing ? _player.pause : _player.play,
                );
              },
            ),
            IconButton(
              icon: const Icon(Icons.forward_10),
              tooltip: 'קדימה 10 שניות',
              onPressed: () =>
                  _player.seek(_player.position + const Duration(seconds: 10)),
            ),
            const SizedBox(width: 16),
            const Text('מהירות:'),
            const SizedBox(width: 8),
            DropdownButton<double>(
              value: _speed,
              items: const [0.75, 1.0, 1.25, 1.5, 2.0]
                  .map(
                    (s) => DropdownMenuItem<double>(
                      value: s,
                      child: Text('${s}x'),
                    ),
                  )
                  .toList(),
              onChanged: (s) {
                if (s == null) return;
                setState(() => _speed = s);
                unawaited(_player.setSpeed(s));
              },
            ),
          ],
        ),
      ],
    );
  }
}
