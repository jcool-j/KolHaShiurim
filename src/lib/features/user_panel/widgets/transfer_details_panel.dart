import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:just_audio/just_audio.dart';
import 'package:kosher_dart/kosher_dart.dart';
import 'package:material_hebrew_date_picker/material_hebrew_date_picker.dart';
import 'package:path/path.dart' as p;
import 'package:kol_hashiurim/utils/safe_subfolder.dart';
import 'package:kol_hashiurim/core/database/database.dart';
import 'package:kol_hashiurim/core/providers/providers.dart';
import 'package:kol_hashiurim/models/app_user.dart';
import 'package:kol_hashiurim/models/device_info.dart';
import 'package:kol_hashiurim/features/user_panel/providers/user_panel_providers.dart';
import 'package:kol_hashiurim/features/user_panel/utils/permission_selection.dart';
import 'package:kol_hashiurim/services/log_service.dart';
import 'package:kol_hashiurim/utils/lesson_file_name.dart';
import 'package:kol_hashiurim/utils/wav_utils.dart';

class TransferDetailsPanel extends ConsumerStatefulWidget {
  final File? selectedFile;
  final VoidCallback onCopyComplete;
  const TransferDetailsPanel({
    super.key,
    required this.selectedFile,
    required this.onCopyComplete,
  });
  @override
  ConsumerState<TransferDetailsPanel> createState() =>
      _TransferDetailsPanelState();
}

class _TransferDetailsPanelState extends ConsumerState<TransferDetailsPanel> {
  UserPermissionInfo? _selectedPermission;
  String? _selectedSpecificPath;
  JewishDate _selectedDate = JewishDate();
  final _topicController = TextEditingController();
  bool _isCopying = false;
  AppSetting? _appSettings;
  late final LogService _logService;
  AudioPlayer? _audioPlayer;
  Future<void> _pendingAudioChange = Future<void>.value();
  double? _pendingSeekMillis;
  // WAV preview support: duration read from the file header and a normalized
  // temp copy, for WAVs the Windows audio stack reports as 00:00 / cannot play.
  Duration? _wavDuration;
  File? _previewTempFile;
  final List<List<String>> _hebrewKeys = const [
    ['-', '0', '9', '8', '7', '6', '5', '4', '3', '2', '1'],
    ['(', ')', 'פ', 'ם', 'ן', 'ו', 'ט', 'א', 'ר', 'ק', '\''],
    [',', 'ף', 'ך', 'ל', 'ח', 'י', 'ע', 'כ', 'ג', 'ד', 'ש'],
    ['.', 'ץ', 'ת', 'צ', 'מ', 'נ', 'ה', 'ב', 'ס', 'ז'],
  ];
  @override
  void initState() {
    super.initState();
    _logService = ref.read(logServiceProvider);
    _audioPlayer = AudioPlayer();
    _loadSettings();
    if (widget.selectedFile != null) {
      // Ensure the preview player is initialized for the initially selected file.
      _pendingAudioChange = _handleFileChange();
    }
    _logService.logInfo('Transfer Details Panel initialized.');
  }

  @override
  void didUpdateWidget(covariant TransferDetailsPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.selectedFile != oldWidget.selectedFile) {
      _pendingAudioChange = _pendingAudioChange.then(
        (_) => _handleFileChange(),
      );
    }
  }

  /// Handles the safe transition between audio files to prevent threading errors
  /// on Windows (avoiding race conditions between stop and setFilePath).
  Future<void> _handleFileChange() async {
    if (!mounted) return;
    // Always reset UI form when selection changes.
    _resetForm();
    final audioPlayer = _audioPlayer;
    if (audioPlayer == null || widget.selectedFile == null) {
      return;
    }
    try {
      // Stop playback properly and wait for it to finish.
      if (audioPlayer.playing ||
          audioPlayer.processingState != ProcessingState.idle) {
        await audioPlayer.stop();
      }
      // Load new file only if widget is still mounted.
      if (mounted && widget.selectedFile != null) {
        final path = await _previewPathFor(widget.selectedFile!);
        await audioPlayer.setFilePath(path);
      }
    } catch (e) {
      _logService.logError(
        "Error switching audio source",
        e,
        StackTrace.current,
      );
    }
  }

  Future<void> _clearPreviewTemp() async {
    final temp = _previewTempFile;
    _previewTempFile = null;
    if (temp != null) {
      try {
        if (await temp.exists()) await temp.delete();
      } catch (_) {}
    }
  }

  /// Returns the path to play for [file]. WAV files are rewritten into a
  /// temp copy with a clean header so they play and show their real length.
  Future<String> _previewPathFor(File file) async {
    _wavDuration = null;
    await _clearPreviewTemp();
    if (p.extension(file.path).toLowerCase() != '.wav') {
      return file.path;
    }
    try {
      final info = await readWavInfo(file);
      if (info == null) return file.path;
      _wavDuration = info.duration;
      final temp = File(
        p.join(
          Directory.systemTemp.path,
          'kol_hashiurim_preview_${DateTime.now().microsecondsSinceEpoch}.wav',
        ),
      );
      if (await writeCanonicalWavCopy(file, temp, info)) {
        _previewTempFile = temp;
        return temp.path;
      }
    } catch (e, st) {
      _logService.logError('Failed to prepare WAV preview', e, st);
    }
    return file.path;
  }

  Future<void> _loadSettings() async {
    _logService.logInfo('Loading app settings for user panel.');
    try {
      final settings = await ref.read(databaseProvider).getAppSettings();
      if (mounted) {
        setState(() {
          _appSettings = settings;
        });
        _logService.logInfo('App settings loaded successfully for user panel.');
      }
    } catch (e, st) {
      _logService.logError('Failed to load app settings for user panel', e, st);
    }
  }

  @override
  void dispose() {
    _topicController.dispose();
    _audioPlayer?.dispose();
    _clearPreviewTemp();
    super.dispose();
  }

  /// Historically we disposed/recreated the audio player around transfers to
  /// release file locks. On Windows this pattern can trigger native threading
  /// issues in the audio plugin during a transfer, potentially crashing the app.
  ///
  /// Instead, pause playback and keep the same player instance alive.
  Future<void> _suspendAudioPlayer() async {
    final audioPlayer = _audioPlayer;
    if (audioPlayer == null) {
      return;
    }
    try {
      await audioPlayer.pause();
    } catch (e, st) {
      _logService.logError(
        'Failed to pause audio player before transfer',
        e,
        st,
      );
    }
  }

  Future<void> _restoreAudioPlayer() async {
    // No-op: we keep the same player instance alive to avoid plugin churn.
  }
  void _resetForm() {
    _logService.logInfo('Resetting transfer form.');
    setState(() {
      _selectedPermission = null;
      _selectedSpecificPath = null;
      _topicController.clear();
      _selectedDate = JewishDate();
      _pendingSeekMillis = null;
    });
  }

  String _getNewFileName(UserPermissionInfo? permission) {
    if (permission == null || widget.selectedFile == null) {
      return 'שם קובץ...';
    }
    final extension = (_appSettings?.convertToMp3 ?? false)
        ? '.mp3'
        : p.extension(widget.selectedFile!.path);
    final safeFileName = buildLessonFileName(
      number: null,
      date: _selectedDate,
      topic: _topicController.text,
      extension: extension,
    );
    _logService.logInfo('Generated new file name preview: $safeFileName');
    return safeFileName;
  }

  Future<String> _determineFinalFileName({
    required UserPermissionInfo permission,
    required String? specificPath,
  }) async {
    if (widget.selectedFile == null) {
      _logService.logError(
        "Cannot determine final filename, selection is incomplete.",
        null,
        StackTrace.current,
      );
      throw Exception("Cannot determine filename, selection is incomplete.");
    }
    final extension = (_appSettings?.convertToMp3 ?? false)
        ? '.mp3'
        : p.extension(widget.selectedFile!.path);
    final baseDirectory = permission.rabbi.targetPath;
    final destinationDirectory =
        (specificPath != null && specificPath.isNotEmpty)
        ? (joinInside(baseDirectory, specificPath) ?? baseDirectory)
        : baseDirectory;
    int nextNumber = 1;
    try {
      final dir = Directory(destinationDirectory);
      if (await dir.exists()) {
        int maxNumber = 0;
        final regex = RegExp(r'^(\d+)\s*-');
        await for (final entity in dir.list()) {
          if (entity is File) {
            final filename = p.basename(entity.path);
            final match = regex.firstMatch(filename);
            if (match != null) {
              final number = int.tryParse(match.group(1)!);
              if (number != null && number > maxNumber) {
                maxNumber = number;
              }
            }
          }
        }
        nextNumber = maxNumber + 1;
      }
    } catch (e, st) {
      _logService.logError(
        "Error determining next file number in '$destinationDirectory'. Defaulting to 1.",
        e,
        st,
      );
      nextNumber = 1;
    }
    _logService.logInfo(
      "Determined next file number in folder is $nextNumber.",
    );
    final safeFileName = buildLessonFileName(
      number: nextNumber,
      date: _selectedDate,
      topic: _topicController.text,
      extension: extension,
    );
    _logService.logInfo('Determined final file name: $safeFileName');
    return safeFileName;
  }

  Future<void> _showPostCopyOptionsDialog(
    File sourceFile,
    String newFileName,
  ) async {
    if (!mounted) {
      _logService.logWarning(
        'Skipping post-copy dialog because widget is unmounted.',
      );
      return;
    }
    final scaffoldMessenger = ScaffoldMessenger.of(context);
    final theme = Theme.of(context);
    final deleteSource = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (dialogContext) {
        return AlertDialog(
          title: const Row(
            children: [
              Icon(Icons.check_circle, color: Colors.green),
              SizedBox(width: 8),
              Text('העתקה הושלמה!'),
            ],
          ),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text("הקובץ הועבר בהצלחה בשם:"),
              const SizedBox(height: 8),
              Text(
                newFileName,
                style: const TextStyle(
                  fontWeight: FontWeight.bold,
                  fontSize: 16,
                ),
              ),
              const SizedBox(height: 16),
              const Text("מה ברצונך לעשות עם קובץ המקור?"),
            ],
          ),
          actions: [
            TextButton(
              child: const Text("השאר קובץ מקור"),
              onPressed: () => Navigator.of(dialogContext).pop(false),
            ),
            FilledButton.tonal(
              style: FilledButton.styleFrom(
                backgroundColor: theme.colorScheme.errorContainer,
                foregroundColor: theme.colorScheme.onErrorContainer,
              ),
              child: const Text("מחק קובץ מקור"),
              onPressed: () => Navigator.of(dialogContext).pop(true),
            ),
          ],
        );
      },
    );
    if (deleteSource == true) {
      try {
        // A paused Windows preview still owns the source file. Wait for any
        // source switch, then release native resources before deleting it.
        // Keep the Dart player instance instead of disposing/recreating it.
        await _pendingAudioChange;
        await _audioPlayer?.stop();
        await sourceFile.delete();
        _logService.logUserActivity(
          'Source file ${sourceFile.path} deleted successfully by user request.',
        );
        if (mounted) {
          scaffoldMessenger.showSnackBar(
            const SnackBar(
              content: Text('קובץ המקור נמחק בהצלחה.'),
              backgroundColor: Colors.orange,
            ),
          );
        }
      } catch (e, st) {
        _logService.logError(
          'Failed to delete source file ${sourceFile.path}',
          e,
          st,
        );
        if (mounted) {
          scaffoldMessenger.showSnackBar(
            SnackBar(
              content: Text('שגיאה במחיקת קובץ המקור: $e'),
              backgroundColor: Colors.red,
            ),
          );
        }
      }
    }
    if (!mounted) return;
    ref.read(lastCopiedFileNameProvider.notifier).state = null;
    widget.onCopyComplete();
  }

  Future<void> _copyFile() async {
    if (widget.selectedFile == null || _appSettings == null) {
      _logService.logWarning(
        'Attempted to copy file with missing selections (file, permission, or settings).',
      );
      return;
    }
    final permissions = ref
        .read(allowedRabbisProvider)
        .maybeWhen(data: (data) => data, orElse: () => <UserPermissionInfo>[]);
    final resolvedSelection = resolvePermissionSelection(
      selectedPermission: _selectedPermission,
      selectedSpecificPath: _selectedSpecificPath,
      availablePermissions: permissions,
    );
    if (resolvedSelection.permission == null) {
      _logService.logWarning(
        'Attempted to copy file without a valid permission selection.',
      );
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('יש לבחור רב יעד להעברה'),
          backgroundColor: Colors.orange,
        ),
      );
      return;
    }
    if (mounted &&
        (resolvedSelection.permission != _selectedPermission ||
            resolvedSelection.specificPath != _selectedSpecificPath)) {
      setState(() {
        _selectedPermission = resolvedSelection.permission;
        _selectedSpecificPath = resolvedSelection.specificPath;
      });
    }
    if (resolvedSelection.isPathSelectionRequired &&
        resolvedSelection.specificPath == null) {
      final scaffoldMessenger = ScaffoldMessenger.of(context);
      scaffoldMessenger.showSnackBar(
        const SnackBar(
          content: Text('יש לבחור תיקיית משנה ליעד'),
          backgroundColor: Colors.orange,
        ),
      );
      return;
    }
    final scaffoldMessenger = ScaffoldMessenger.of(context);
    final selectedPermission = resolvedSelection.permission;
    final selectedSpecificPath = resolvedSelection.specificPath;
    if (selectedPermission == null) {
      scaffoldMessenger.showSnackBar(
        const SnackBar(
          content: Text('יש לבחור רב יעד להעברה'),
          backgroundColor: Colors.orange,
        ),
      );
      return;
    }
    await _suspendAudioPlayer();
    setState(() => _isCopying = true);
    ref.read(lastCopiedFileNameProvider.notifier).state = null;
    final authState = ref.read(authStateProvider);
    final sourceFile = widget.selectedFile!;
    _logService.logUserActivity(
      'User initiating file transfer for: ${sourceFile.path}',
    );
    try {
      final fileSize = await sourceFile.length();
      _logService.logInfo('Source file size: $fileSize bytes.');
    } catch (e, st) {
      _logService.logWarning('Failed to read source file size: $e');
      _logService.logError('Error reading source file size.', e, st);
    }
    try {
      // Same guards as the upload wizard: the device may have been unplugged
      // or the permission changed since the form was filled.
      final session = authState.mapOrNull(user: (user) => user);
      final mount = session?.mountPath;
      final serial = session?.sourceSerial ?? session?.device?.serialNumber;
      if (session != null && mount != null && serial != null) {
        final device = ConnectedDeviceInfo(
          mountPath: mount,
          serialNumber: serial,
        );
        if (!await ref.read(deviceServiceProvider).isDeviceMounted(device)) {
          throw StateError('ההתקן שממנו נבחר הקובץ אינו מחובר.');
        }
      }
      if (session != null) {
        final currentPermissions = await ref
            .read(databaseProvider)
            .currentUploadPermissions(session.user.id);
        final current = currentPermissions
            .where((item) => item.rabbi.id == selectedPermission.rabbi.id)
            .firstOrNull;
        final allowedPaths = current == null
            ? const <String>[]
            : (current.specificPaths.isEmpty
                  ? const ['']
                  : current.specificPaths.map((path) => path ?? '').toSet());
        if (current == null ||
            !p.equals(
              current.rabbi.targetPath,
              selectedPermission.rabbi.targetPath,
            ) ||
            !allowedPaths.contains(selectedSpecificPath ?? '')) {
          if (mounted) ref.invalidate(allowedRabbisProvider);
          throw StateError('הרשאת היעד השתנתה. בחר יעד מחדש.');
        }
      }
      final newFileName = await _determineFinalFileName(
        permission: selectedPermission,
        specificPath: selectedSpecificPath,
      );
      final baseDirectory = selectedPermission.rabbi.targetPath;
      final destinationDirectory =
          (selectedSpecificPath != null && selectedSpecificPath.isNotEmpty)
          ? p.join(baseDirectory, selectedSpecificPath)
          : baseDirectory;
      final fileService = ref.read(fileServiceProvider);
      _logService.logInfo(
        'Copying/converting file from ${sourceFile.path} to $destinationDirectory (Convert to MP3: ${_appSettings!.convertToMp3})',
      );
      _logService.logInfo(
        'User target details: rabbi="${selectedPermission.rabbi.name}", base="$baseDirectory", specific="${selectedSpecificPath ?? ''}".',
      );
      final database = ref.read(databaseProvider);
      final published = _appSettings!.convertToMp3
          ? await fileService.convertAndCopyFile(
              sourceFile: sourceFile,
              destinationDirectory: destinationDirectory,
              newFileName: newFileName,
              bitrate: _appSettings!.mp3Bitrate,
            )
          : await fileService.copyFile(
              sourceFile: sourceFile,
              destinationDirectory: destinationDirectory,
              newFileName: newFileName,
            );
      final destinationPath = published.path;
      // The lesson is already published at this point. A failure to write the
      // transfer history must not look like a failed copy (no error snackbar,
      // no skipped delete-source dialog, no duplicate on retry).
      try {
        await authState.maybeWhen(
          user: (user, device, mountPath, sourceSerial) async {
            await database.logTransfer(
              TransfersCompanion.insert(
                userId: user.id,
                sourceFile: sourceFile.path,
                destinationFile: destinationPath,
                timestamp: DateTime.now(),
              ),
            );
            _logService.logUserActivity(
              'Transfer logged for user ${user.name}: Source ${sourceFile.path}, Destination: $destinationPath',
            );
          },
          orElse: () {
            _logService.logInfo(
              'Transfer completed but no user active to log to DB. Source: ${sourceFile.path}, Destination: $destinationPath',
            );
          },
        );
      } catch (error, stackTrace) {
        _logService.logError(
          'Transfer saved but transfer history could not be updated',
          error,
          stackTrace,
        );
      }
      final publishedName = p.basename(destinationPath);
      _logService.logInfo('File transfer successful: $publishedName');
      try {
        if (!mounted) return;
        await _showPostCopyOptionsDialog(sourceFile, publishedName);
      } catch (e, st) {
        _logService.logError('Failed to show post-copy dialog.', e, st);
      }
    } catch (e, st) {
      _logService.logError(
        'Error during file transfer from ${sourceFile.path}',
        e,
        st,
      );
      scaffoldMessenger.showSnackBar(
        SnackBar(
          content: Text('שגיאה בהעתקת הקובץ: $e'),
          backgroundColor: Colors.red,
        ),
      );
    } finally {
      if (mounted) {
        setState(() => _isCopying = false);
      }
      await _restoreAudioPlayer();
    }
  }

  Future<void> _pickHebrewDate() async {
    _logService.logUserActivity(
      'User opened Hebrew date picker. Current date: ${_selectedDate.toString()}',
    );
    final initial = _selectedDate.getGregorianCalendar();
    final currentJewishYear = JewishDate().getJewishYear();
    final firstHebrew =
        (JewishDate()
              ..setJewishDate(currentJewishYear - 30, JewishDate.TISHREI, 1))
            .getGregorianCalendar();
    final lastHebrew =
        (JewishDate()
              ..setJewishDate(currentJewishYear + 50, JewishDate.ELUL, 29))
            .getGregorianCalendar();
    final DateTime? picked = await showMaterialHebrewDatePicker(
      context: context,
      initialDate: initial,
      firstDate: firstHebrew,
      lastDate: lastHebrew,
      hebrewFormat: true,
    );
    if (picked != null) {
      final newJd = JewishDate();
      newJd.setDate(picked);
      setState(() => _selectedDate = newJd);
      _logService.logInfo('User selected Hebrew date: ${newJd.toString()}');
    } else {
      _logService.logInfo('Hebrew date picker cancelled.');
    }
  }

  /// Inserts [text] at the cursor (or replaces the selection) instead of
  /// always appending at the end, so the topic can be edited in the middle.
  void _insertTopicText(String text) {
    final value = _topicController.value;
    final sel = value.selection;
    final start = sel.isValid ? sel.start : value.text.length;
    final end = sel.isValid ? sel.end : value.text.length;
    final newText = value.text.replaceRange(start, end, text);
    _topicController.value = TextEditingValue(
      text: newText,
      selection: TextSelection.collapsed(offset: start + text.length),
    );
    setState(() {});
  }

  /// Deletes the selection, or the character before the cursor.
  void _backspaceTopicText() {
    final value = _topicController.value;
    final sel = value.selection;
    final text = value.text;
    if (text.isEmpty) return;
    var start = sel.isValid ? sel.start : text.length;
    final end = sel.isValid ? sel.end : text.length;
    if (start == end) {
      if (start == 0) return;
      start -= 1;
    }
    _topicController.value = TextEditingValue(
      text: text.replaceRange(start, end, ''),
      selection: TextSelection.collapsed(offset: start),
    );
    setState(() {});
  }

  Widget _buildHebrewKeyboard(Color buttonColor, Color textColor) {
    final buttonStyle = ElevatedButton.styleFrom(
      backgroundColor: buttonColor,
      foregroundColor: textColor,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
      padding: const EdgeInsets.symmetric(vertical: 16),
    );
    const keyTextStyle = TextStyle(fontSize: 22, fontWeight: FontWeight.bold);
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (var row in _hebrewKeys)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 3.0),
            child: Row(
              children: row.map((key) {
                return Expanded(
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 3.0),
                    child: ElevatedButton(
                      style: buttonStyle,
                      onPressed: () => _insertTopicText(key),
                      child: Text(key, style: keyTextStyle),
                    ),
                  ),
                );
              }).toList(),
            ),
          ),
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 3.0),
          child: Row(
            children: [
              Expanded(
                flex: 2,
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 3.0),
                  child: ElevatedButton(
                    style: buttonStyle.copyWith(
                      padding: WidgetStateProperty.all(
                        const EdgeInsets.symmetric(vertical: 16),
                      ),
                    ),
                    onPressed: _backspaceTopicText,
                    child: const Icon(Icons.backspace_outlined, size: 22),
                  ),
                ),
              ),
              Expanded(
                flex: 8,
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 3.0),
                  child: ElevatedButton.icon(
                    style: buttonStyle,
                    onPressed: () => _insertTopicText(' '),
                    icon: const Icon(Icons.space_bar),
                    label: const Text('רווח', style: TextStyle(fontSize: 16)),
                  ),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildAudioPlayer() {
    final audioPlayer = _audioPlayer;
    if (audioPlayer == null) {
      return const SizedBox.shrink();
    }
    String formatDuration(Duration? d) {
      if (d == null) return "--:--";
      String two(int v) => v.toString().padLeft(2, '0');
      final hours = d.inHours;
      final minutes = two(d.inMinutes.remainder(60));
      final seconds = two(d.inSeconds.remainder(60));
      return hours > 0 ? "$hours:$minutes:$seconds" : "$minutes:$seconds";
    }

    return Card(
      clipBehavior: Clip.antiAlias,
      elevation: 2,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8.0, vertical: 4.0),
        child: StreamBuilder<PlayerState>(
          stream: audioPlayer.playerStateStream,
          builder: (context, snapshot) {
            final playerState = snapshot.data;
            final processingState = playerState?.processingState;
            final playing = playerState?.playing;
            Widget playPauseButton;
            if (processingState == ProcessingState.loading ||
                processingState == ProcessingState.buffering) {
              playPauseButton = const SizedBox(
                width: 48.0,
                height: 48.0,
                child: Padding(
                  padding: EdgeInsets.all(8.0),
                  child: CircularProgressIndicator(),
                ),
              );
            } else if (playing != true) {
              playPauseButton = IconButton(
                icon: const Icon(Icons.play_arrow),
                iconSize: 32,
                onPressed: audioPlayer.play,
              );
            } else if (processingState != ProcessingState.completed) {
              playPauseButton = IconButton(
                icon: const Icon(Icons.pause),
                iconSize: 32,
                onPressed: audioPlayer.pause,
              );
            } else {
              playPauseButton = IconButton(
                icon: const Icon(Icons.replay),
                iconSize: 32,
                onPressed: () => audioPlayer.seek(Duration.zero),
              );
            }
            return StreamBuilder<Duration?>(
              stream: audioPlayer.durationStream,
              builder: (context, snapshot) {
                var duration = snapshot.data ?? Duration.zero;
                if (duration == Duration.zero && _wavDuration != null) {
                  duration = _wavDuration!;
                }
                return StreamBuilder<Duration>(
                  stream: audioPlayer.positionStream,
                  builder: (context, snapshot) {
                    var position = snapshot.data ?? Duration.zero;
                    if (position > duration) position = duration;
                    return Row(
                      children: [
                        playPauseButton,
                        Text(
                          formatDuration(position),
                          style: Theme.of(context).textTheme.bodySmall,
                        ),
                        Expanded(
                          child: Slider(
                            activeColor: Theme.of(context).colorScheme.primary,
                            inactiveColor: Theme.of(
                              context,
                            ).colorScheme.onSurface.withAlpha(77),
                            value:
                                (_pendingSeekMillis ??
                                        position.inMilliseconds.toDouble())
                                    .clamp(
                                      0,
                                      duration.inMilliseconds.toDouble(),
                                    ),
                            max: duration.inMilliseconds.toDouble(),
                            onChanged: (value) =>
                                setState(() => _pendingSeekMillis = value),
                            onChangeEnd: (value) {
                              audioPlayer.seek(
                                Duration(milliseconds: value.round()),
                              );
                              setState(() => _pendingSeekMillis = null);
                            },
                          ),
                        ),
                        Text(
                          formatDuration(duration),
                          style: Theme.of(context).textTheme.bodySmall,
                        ),
                        StreamBuilder<double>(
                          stream: audioPlayer.volumeStream,
                          builder: (context, snapshot) {
                            return Row(
                              children: [
                                Icon(
                                  (snapshot.data ?? 1.0) > 0
                                      ? Icons.volume_up
                                      : Icons.volume_off,
                                  size: 20,
                                  color: Theme.of(
                                    context,
                                  ).colorScheme.secondary,
                                ),
                                SizedBox(
                                  width: 100,
                                  child: Slider(
                                    activeColor: Theme.of(
                                      context,
                                    ).colorScheme.secondary,
                                    inactiveColor: Theme.of(
                                      context,
                                    ).colorScheme.onSurface.withAlpha(77),
                                    value: snapshot.data ?? 1.0,
                                    onChanged: audioPlayer.setVolume,
                                  ),
                                ),
                              ],
                            );
                          },
                        ),
                      ],
                    );
                  },
                );
              },
            );
          },
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final allowedRabbisAsync = ref.watch(allowedRabbisProvider);
    final lastCopiedFileName = ref.watch(lastCopiedFileNameProvider);
    final theme = Theme.of(context);
    final buttonColor = theme.colorScheme.secondaryContainer;
    final buttonTextColor = theme.colorScheme.onSecondaryContainer;
    if (_appSettings == null) {
      return const Center(child: CircularProgressIndicator());
    }
    return Card(
      margin: const EdgeInsets.fromLTRB(4, 8, 8, 8),
      child: Padding(
        padding: const EdgeInsets.all(16.0),
        child: AbsorbPointer(
          absorbing: _isCopying,
          child: AnimatedOpacity(
            duration: const Duration(milliseconds: 300),
            opacity: _isCopying ? 0.5 : 1.0,
            child: _buildFormContent(
              theme,
              allowedRabbisAsync,
              buttonColor,
              buttonTextColor,
              lastCopiedFileName,
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildFormContent(
    ThemeData theme,
    AsyncValue<List<UserPermissionInfo>> allowedRabbisAsync,
    Color buttonColor,
    Color buttonTextColor,
    String? lastCopiedFileName,
  ) {
    if (widget.selectedFile == null) {
      return Center(
        child: (lastCopiedFileName != null)
            ? Card(
                color: Colors.green.shade50,
                child: Padding(
                  padding: const EdgeInsets.all(16.0),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Icon(
                        Icons.check_circle,
                        color: Colors.green,
                        size: 48,
                      ),
                      const SizedBox(height: 16),
                      Text(
                        'העתקה הושלמה!',
                        style: theme.textTheme.titleLarge?.copyWith(
                          color: Colors.green.shade800,
                        ),
                      ),
                      const SizedBox(height: 8),
                      Text(lastCopiedFileName, textAlign: TextAlign.center),
                      const SizedBox(height: 24),
                      const Text('בחר קובץ נוסף מהרשימה להעתקה.'),
                    ],
                  ),
                ),
              )
            : Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Icon(
                    Icons.arrow_forward,
                    size: 48,
                    color: theme.disabledColor,
                  ),
                  const SizedBox(height: 16),
                  Text(
                    'בחר קובץ מהרשימה כדי להתחיל',
                    style: theme.textTheme.headlineSmall,
                  ),
                ],
              ),
      );
    }
    final permissions =
        allowedRabbisAsync.value ?? const <UserPermissionInfo>[];
    final resolvedSelection = resolvePermissionSelection(
      selectedPermission: _selectedPermission,
      selectedSpecificPath: _selectedSpecificPath,
      availablePermissions: permissions,
    );
    if (mounted &&
        (resolvedSelection.permission != _selectedPermission ||
            resolvedSelection.specificPath != _selectedSpecificPath)) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) {
          return;
        }
        setState(() {
          _selectedPermission = resolvedSelection.permission;
          _selectedSpecificPath = resolvedSelection.specificPath;
        });
      });
    }
    final showPathSelector = resolvedSelection.isPathSelectionRequired;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text('פרטי העברה', style: theme.textTheme.headlineSmall),
        const Divider(height: 24),
        Expanded(
          child: SingleChildScrollView(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: const Icon(Icons.file_present),
                  title: const Text('קובץ מקור:'),
                  subtitle: Text(p.basename(widget.selectedFile!.path)),
                ),
                const SizedBox(height: 12),
                _buildAudioPlayer(),
                const SizedBox(height: 20),
                allowedRabbisAsync.when(
                  data: (permissions) =>
                      DropdownButtonFormField<UserPermissionInfo>(
                        initialValue: resolvedSelection.permission,
                        items: permissions
                            .map(
                              (p) => DropdownMenuItem(
                                value: p,
                                child: Text(p.rabbi.name),
                              ),
                            )
                            .toList(),
                        onChanged: (val) {
                          setState(() {
                            _selectedPermission = val;
                            if (val != null) {
                              if (val.specificPaths.length == 1) {
                                _selectedSpecificPath = val.specificPaths.first;
                              } else {
                                _selectedSpecificPath = null;
                              }
                            } else {
                              _selectedSpecificPath = null;
                            }
                          });
                          _logService.logUserActivity(
                            'User selected rabbi: ${val?.rabbi.name}',
                          );
                        },
                        decoration: const InputDecoration(
                          labelText: 'בחר רב',
                          border: OutlineInputBorder(),
                        ),
                      ),
                  loading: () =>
                      const Center(child: CircularProgressIndicator()),
                  error: (err, stack) {
                    _logService.logError(
                      'Error loading allowed rabbis',
                      err,
                      stack,
                    );
                    return Text('שגיאה: $err');
                  },
                ),
                if (showPathSelector) ...[
                  const SizedBox(height: 16),
                  DropdownButtonFormField<String?>(
                    initialValue: resolvedSelection.specificPath,
                    items: resolvedSelection.permission!.specificPaths
                        .map(
                          (path) => DropdownMenuItem(
                            value: path,
                            child: Text(path ?? 'תיקיית הבסיס'),
                          ),
                        )
                        .toList(),
                    onChanged: (val) {
                      setState(() => _selectedSpecificPath = val);
                      _logService.logUserActivity(
                        'User selected specific path: $val',
                      );
                    },
                    decoration: const InputDecoration(
                      labelText: 'בחר תיקיית משנה ליעד',
                      border: OutlineInputBorder(),
                    ),
                  ),
                ],
                const SizedBox(height: 16),
                TextField(
                  controller: _topicController,
                  decoration: const InputDecoration(
                    labelText: 'נושא השיעור (אופציונלי)',
                    border: OutlineInputBorder(),
                  ),
                  onChanged: (_) => setState(() {}),
                  textDirection: TextDirection.rtl,
                  textAlign: TextAlign.start,
                ),
                const SizedBox(height: 16),
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  shape: RoundedRectangleBorder(
                    side: BorderSide(color: theme.disabledColor),
                    borderRadius: BorderRadius.circular(8),
                  ),
                  title: Text(
                    'תאריך השיעור: ${(HebrewDateFormatter()..hebrewFormat = true).format(_selectedDate)}',
                  ),
                  trailing: const Icon(Icons.calendar_today),
                  onTap: _pickHebrewDate,
                ),
                const SizedBox(height: 24),
                _buildHebrewKeyboard(buttonColor, buttonTextColor),
                const SizedBox(height: 24),
                Text('שם קובץ היעד:', style: theme.textTheme.titleMedium),
                const SizedBox(height: 4),
                SelectableText(
                  _getNewFileName(resolvedSelection.permission),
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: theme.colorScheme.secondary,
                  ),
                  maxLines: 2,
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 16),
        ElevatedButton.icon(
          icon: _isCopying
              ? const SizedBox(
                  width: 20,
                  height: 20,
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    color: Colors.white,
                  ),
                )
              : const Icon(Icons.copy_all_outlined),
          label: const Text('העתק את השיעור'),
          style: ElevatedButton.styleFrom(
            padding: const EdgeInsets.symmetric(vertical: 20),
            backgroundColor: theme.colorScheme.primary,
            foregroundColor: theme.colorScheme.onPrimary,
            textStyle: theme.textTheme.titleMedium?.copyWith(
              color: theme.colorScheme.onPrimary,
              fontWeight: FontWeight.bold,
            ),
          ),
          onPressed: resolvedSelection.permission == null ? null : _copyFile,
        ),
      ],
    );
  }
}
