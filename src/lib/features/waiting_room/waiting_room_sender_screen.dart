import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:kosher_dart/kosher_dart.dart';
import 'package:material_hebrew_date_picker/material_hebrew_date_picker.dart';
import 'package:path/path.dart' as p;
import 'package:kol_hashiurim/core/database/database.dart';
import 'package:kol_hashiurim/core/providers/providers.dart';
import 'package:kol_hashiurim/features/uploader/wizard/device_file_browser.dart';
import 'package:kol_hashiurim/features/uploader/wizard/name_helpers.dart';
import 'package:kol_hashiurim/features/uploader/wizard/preview_player.dart';
import 'package:kol_hashiurim/features/uploader/wizard/trim_service.dart';
import 'package:kol_hashiurim/features/waiting_room/waiting_room_providers.dart';
import 'package:kol_hashiurim/models/device_info.dart';
import 'package:kol_hashiurim/utils/file_name_sanitizer.dart';

/// Waiting room sender wizard: no sign-in. Choose a recording on a removable
/// device, name and trim it, choose where it should go in the local lessons
/// folder, add a note and send it to the station manager for approval.
class WaitingRoomSenderScreen extends ConsumerStatefulWidget {
  const WaitingRoomSenderScreen({super.key});

  @override
  ConsumerState<WaitingRoomSenderScreen> createState() =>
      _WaitingRoomSenderScreenState();
}

class _WaitingRoomSenderScreenState
    extends ConsumerState<WaitingRoomSenderScreen> {
  int _step = 0;
  ConnectedDeviceInfo? _device;
  File? _selectedFile;
  Duration? _duration;
  JewishDate _date = JewishDate();
  Rabbi? _rabbi;
  List<String> _folder = const [];
  List<String> _subfolders = const [];
  int _folderLoad = 0;
  bool _loadingSubfolders = false;
  bool _busy = false;
  String? _message;
  final _name = TextEditingController();
  final _note = TextEditingController();
  final _startH = TextEditingController();
  final _startM = TextEditingController();
  final _startS = TextEditingController();
  final _endH = TextEditingController();
  final _endM = TextEditingController();
  final _endS = TextEditingController();

  @override
  void dispose() {
    for (final c in [
      _name,
      _note,
      _startH,
      _startM,
      _startS,
      _endH,
      _endM,
      _endS,
    ]) {
      c.dispose();
    }
    super.dispose();
  }

  Duration _read(
    TextEditingController h,
    TextEditingController m,
    TextEditingController s,
  ) {
    int v(TextEditingController c) => int.tryParse(c.text.trim()) ?? 0;
    return Duration(hours: v(h), minutes: v(m), seconds: v(s));
  }

  Duration get _cutStart => _read(_startH, _startM, _startS);
  Duration get _cutEnd => _read(_endH, _endM, _endS);
  bool get _hasTrim => _cutStart > Duration.zero || _cutEnd > Duration.zero;

  String get _extension =>
      _selectedFile == null ? '' : p.extension(_selectedFile!.path);

  String get _finalFileName {
    final base = _name.text.trim();
    final fallback = '\u05e9\u05d9\u05e2\u05d5\u05e8$_extension';
    if (base.isEmpty) return fallback;
    return sanitizeFileName('$base$_extension', fallback: fallback);
  }

  String? get _relativeTarget => _folder.isEmpty ? null : _folder.join('/');

  String? get _destinationDirectory {
    final rabbi = _rabbi;
    if (rabbi == null) return null;
    return p.joinAll([rabbi.targetPath, ..._folder]);
  }

  Future<void> _loadSubfolders() async {
    final dir = _destinationDirectory;
    final load = ++_folderLoad;
    setState(() {
      _subfolders = const [];
      _loadingSubfolders = dir != null;
    });
    var names = <String>[];
    if (dir != null) {
      try {
        names = await Directory(dir)
            .list(followLinks: false)
            .where((e) => e is Directory)
            .map((e) => p.basename(e.path))
            .toList();
        names.sort();
      } catch (_) {
        names = <String>[];
      }
    }
    if (mounted && load == _folderLoad && dir == _destinationDirectory) {
      setState(() {
        _subfolders = names;
        _loadingSubfolders = false;
      });
    }
  }

  void _insert(String piece) {
    final value = _name.value;
    final selection = value.selection;
    final result = insertPiece(
      value.text,
      selection.isValid ? selection.start : value.text.length,
      selection.isValid ? selection.end : value.text.length,
      piece,
    );
    _name.value = TextEditingValue(
      text: result.text,
      selection: TextSelection.collapsed(offset: result.cursor),
    );
    setState(() {});
  }

  Future<void> _insertLessonNumber() async {
    final dir = _destinationDirectory;
    var names = <String>[];
    if (dir != null) {
      try {
        final directory = Directory(dir);
        if (await directory.exists()) {
          names = await directory
              .list()
              .where((e) => e is File)
              .map((e) => p.basename(e.path))
              .toList();
        }
      } catch (_) {
        names = <String>[];
      }
    }
    if (mounted && dir == _destinationDirectory) {
      _insert('${nextLessonNumber(names)}-');
    }
  }

  Future<void> _pickDate() async {
    final year = JewishDate().getJewishYear();
    final first = (JewishDate()..setJewishDate(year - 30, JewishDate.TISHREI, 1))
        .getGregorianCalendar();
    final last = (JewishDate()..setJewishDate(year + 50, JewishDate.ELUL, 29))
        .getGregorianCalendar();
    final picked = await showMaterialHebrewDatePicker(
      context: context,
      initialDate: _date.getGregorianCalendar(),
      firstDate: first,
      lastDate: last,
      hebrewFormat: true,
    );
    if (picked != null && mounted) {
      setState(() => _date = JewishDate.fromDateTime(picked));
    }
  }

  String? _trimError() {
    if (!_hasTrim) return null;
    final total = _duration;
    if (total == null) {
      return _cutEnd > Duration.zero
          ? 'אורך הקובץ לא ידוע, לא ניתן לחתוך את הסוף'
          : null;
    }
    if (_cutStart + _cutEnd >= total) return 'החיתוך גדול מאורך הקובץ';
    return null;
  }

  Future<void> _send() async {
    if (_busy) return;
    final device = _device;
    final source = _selectedFile;
    final rabbi = _rabbi;
    if (device == null || source == null || rabbi == null) {
      setState(() => _message = 'יש לבחור קובץ ורב');
      return;
    }
    final deviceService = ref.read(deviceServiceProvider);
    final repository = ref.read(waitingRoomRepositoryProvider);
    final logService = ref.read(logServiceProvider);
    final relativeTarget = _relativeTarget;
    final fileName = _finalFileName;
    final note = _note.text;
    final cutStart = _cutStart;
    final cutEnd = _cutEnd;
    final total = _duration;
    final hasTrim = _hasTrim;
    setState(() {
      _busy = true;
      _message = null;
    });
    try {
      if (!await deviceService.isDeviceMounted(device)) {
        if (mounted) _resetDisconnectedDevice();
        return;
      }
      var toSend = source;
      if (hasTrim) {
        toSend = await createTrimmedCopy(
          original: source,
          cutStart: cutStart,
          cutEnd: cutEnd,
          total: total,
        );
        if (!await deviceService.isDeviceMounted(device)) {
          if (mounted) _resetDisconnectedDevice();
          return;
        }
      }
      try {
        await repository.createWaitingRoomRequest(
          source: toSend,
          rabbiId: rabbi.id,
          relativeTarget: relativeTarget,
          fileName: fileName,
          senderNote: note,
        );
      } finally {
        // The trimmed copy is a working file next to the source - remove
        // it once the request is staged (or after a failure) so it does
        // not pile up on the device (#21).
        if (toSend.path != source.path) {
          try {
            if (await toSend.exists()) await toSend.delete();
          } catch (_) {
            // The device may already be unplugged.
          }
        }
      }
      if (!mounted) return;
      setState(() {
        _busy = false;
        _step = 3;
      });
    } catch (e) {
      logService.logError('Waiting room send failed', e, null);
      if (!mounted) return;
      setState(() {
        _busy = false;
        _message = 'השליחה נכשלה: $e';
      });
    }
  }

  bool _isSelectedDevice(ConnectedDeviceInfo device) {
    final selected = _device;
    return selected != null &&
        device.serialNumber == selected.serialNumber &&
        p.equals(device.mountPath, selected.mountPath);
  }

  void _resetDisconnectedDevice() {
    setState(() {
      _step = 0;
      _device = null;
      _selectedFile = null;
      _duration = null;
      _busy = false;
      _message = 'ההתקן נותק או הוחלף. יש לבחור מחדש את ההתקן והקובץ.';
    });
  }

  void _startOver() {
    _folderLoad++;
    for (final c in [
      _name,
      _note,
      _startH,
      _startM,
      _startS,
      _endH,
      _endM,
      _endS,
    ]) {
      c.clear();
    }
    setState(() {
      _step = 0;
      _selectedFile = null;
      _duration = null;
      _folder = const [];
      _subfolders = const [];
      _loadingSubfolders = false;
      _message = null;
    });
  }

  @override
  Widget build(BuildContext context) {
    ref.listen(connectedDevicesProvider, (_, next) {
      final devices = next.asData?.value;
      if (_device != null &&
          !_busy &&
          _step < 3 &&
          devices != null &&
          !devices.any(_isSelectedDevice)) {
        _resetDisconnectedDevice();
      }
    });
    const titles = ['בחירת קובץ', 'שם וחיתוך', 'יעד והערה', 'נשלח'];
    return Scaffold(
      appBar: AppBar(
        title: const Text('שליחת שיעור לחדר ההמתנה'),
        bottom: PreferredSize(
          preferredSize: const Size.fromHeight(24),
          child: Padding(
            padding: const EdgeInsets.only(bottom: 4),
            child: Text('שלב ${_step + 1} מתוך 4: ${titles[_step]}'),
          ),
        ),
      ),
      body: Padding(
        padding: const EdgeInsets.all(16),
        child: switch (_step) {
          0 => _pickStep(),
          1 => _editStep(),
          2 => _destinationStep(),
          _ => _doneStep(),
        },
      ),
    );
  }

  Widget _navRow({VoidCallback? onBack, String? nextLabel, VoidCallback? onNext}) {
    return Row(
      children: [
        OutlinedButton.icon(
          onPressed: _busy ? null : (onBack ?? () => Navigator.of(context).maybePop()),
          icon: const Icon(Icons.arrow_forward),
          label: const Text('חזור'),
        ),
        const Spacer(),
        if (nextLabel != null)
          FilledButton(onPressed: _busy ? null : onNext, child: Text(nextLabel)),
      ],
    );
  }

  Widget _pickStep() {
    final allowDocuments =
        ref.watch(appSettingsProvider).valueOrNull?.allowDocuments ?? false;
    final devices = ref.watch(connectedDevicesProvider).valueOrNull ?? const [];
    final current = devices.where(_isSelectedDevice).firstOrNull;
    final file = _selectedFile;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (devices.isEmpty)
          const Padding(
            padding: EdgeInsets.all(8),
            child: Text('חבר התקן נשלף שמכיל את ההקלטה.'),
          )
        else
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: SizedBox(
              width: 360,
              child: DropdownButton<ConnectedDeviceInfo>(
                isExpanded: true,
                hint: const Text('בחר התקן'),
                value: current,
                items: devices
                    .map(
                      (d) => DropdownMenuItem(
                        value: d,
                        child: Text(
                          '${d.mountPath} (${d.serialNumber})',
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                    )
                    .toList(),
                onChanged: (d) => setState(() {
                  _device = d;
                  _selectedFile = null;
                  _duration = null;
                  _message = null;
                }),
              ),
            ),
          ),
        const SizedBox(height: 8),
        Expanded(
          child: current == null
              ? const SizedBox.shrink()
              : Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(
                      flex: 3,
                      child: Card(
                        child: DeviceFileBrowser(
                          key: ValueKey((
                            current.mountPath,
                            current.serialNumber,
                          )),
                          rootPath: current.mountPath,
                          startPath: current.mountPath,
                          includeDocuments: allowDocuments,
                          selected: file,
                          onSelected: (f) => setState(() {
                            _selectedFile = f;
                            _duration = null;
                          }),
                        ),
                      ),
                    ),
                    const SizedBox(width: 16),
                    Expanded(
                      flex: 2,
                      child: Card(
                        child: Padding(
                          padding: const EdgeInsets.all(12),
                          child: file == null
                              ? const Center(
                                  child: Text('בחר קובץ מהרשימה כדי לשמוע אותו'),
                                )
                              : Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      p.basename(file.path),
                                      style: Theme.of(context).textTheme.titleMedium,
                                    ),
                                    const SizedBox(height: 12),
                                    PreviewPlayer(
                                      file: file,
                                      onDuration: (d) => _duration = d,
                                    ),
                                  ],
                                ),
                        ),
                      ),
                    ),
                  ],
                ),
        ),
        const SizedBox(height: 12),
        if (_message != null) Text(_message!),
        _navRow(
          nextLabel: 'בחר',
          onNext: current == null || file == null
              ? null
              : () => setState(() => _step = 1),
        ),
      ],
    );
  }

  Widget _editStep() {
    return ListView(
      children: [
        Text('שם הקובץ', style: Theme.of(context).textTheme.titleMedium),
        const SizedBox(height: 8),
        TextField(
          controller: _name,
          onChanged: (_) => setState(() {}),
          decoration: InputDecoration(
            border: const OutlineInputBorder(),
            hintText: 'כתוב שם או הוסף חלקים בכפתורים',
            suffixText: _extension,
          ),
        ),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            ActionChip(
              label: const Text('הוסף תאריך'),
              onPressed: () => _insert(hebrewDatePiece(_date)),
            ),
            ActionChip(
              label: const Text('הוסף תאריך לועזי'),
              onPressed: () => _insert(gregorianDatePiece(_date)),
            ),
            ActionChip(
              label: const Text('הוסף יום ופרשת שבוע'),
              onPressed: () => _insert(weekdayAndParshaPiece(_date)),
            ),
            ActionChip(
              label: const Text('הוסף מספר שיעור'),
              onPressed: _insertLessonNumber,
            ),
            ActionChip(
              label: const Text('הוסף שנה'),
              onPressed: () => _insert(hebrewYearPiece(_date)),
            ),
            ActionChip(
              avatar: const Icon(Icons.calendar_month, size: 18),
              label: Text(
                'תאריך נבחר: ${hebrewDatePiece(_date)} (${gregorianDatePiece(_date)})',
              ),
              onPressed: _pickDate,
            ),
          ],
        ),
        const SizedBox(height: 24),
        Text('חיתוך הקובץ', style: Theme.of(context).textTheme.titleMedium),
        const SizedBox(height: 4),
        const Text('החיתוך נעשה על עותק. בהתקן יישארו הקובץ המקורי והעותק החתוך.'),
        const SizedBox(height: 8),
        _trimRow('מחק מתחילת השיעור', _startH, _startM, _startS),
        const SizedBox(height: 8),
        _trimRow('מחק מסוף השיעור', _endH, _endM, _endS),
        if (_message != null) ...[const SizedBox(height: 12), Text(_message!)],
        const SizedBox(height: 24),
        _navRow(
          onBack: () => setState(() => _step = 0),
          nextLabel: 'הבא',
          onNext: () {
            final error = _trimError();
            if (error != null) {
              setState(() => _message = error);
              return;
            }
            setState(() {
              _message = null;
              _step = 2;
            });
            unawaited(_loadSubfolders());
          },
        ),
      ],
    );
  }

  Widget _trimRow(
    String label,
    TextEditingController h,
    TextEditingController m,
    TextEditingController s,
  ) {
    Widget field(String hint, TextEditingController c) => SizedBox(
          width: 80,
          child: TextField(
            controller: c,
            keyboardType: TextInputType.number,
            inputFormatters: [FilteringTextInputFormatter.digitsOnly],
            onChanged: (_) => setState(() {}),
            decoration: InputDecoration(
              border: const OutlineInputBorder(),
              labelText: hint,
              isDense: true,
            ),
          ),
        );
    return Row(
      children: [
        SizedBox(width: 170, child: Text(label)),
        field('שעות', h),
        const SizedBox(width: 8),
        field('דקות', m),
        const SizedBox(width: 8),
        field('שניות', s),
      ],
    );
  }

  Widget _destinationStep() {
    final rabbis = ref.watch(allRabbisProvider).valueOrNull ?? const <Rabbi>[];
    final rabbi = rabbis.where((r) => r.id == _rabbi?.id).firstOrNull;
    return ListView(
      children: [
        Text('באיזו תיקייה לשים את השיעור', style: Theme.of(context).textTheme.titleMedium),
        const SizedBox(height: 8),
        DropdownButton<int>(
          hint: const Text('בחר רב'),
          value: rabbi?.id,
          items: rabbis
              .map((r) => DropdownMenuItem<int>(value: r.id, child: Text(r.name)))
              .toList(),
          onChanged: (id) {
            setState(() {
              _rabbi = rabbis.firstWhere((r) => r.id == id);
              _folder = const [];
              _subfolders = const [];
            });
            unawaited(_loadSubfolders());
          },
        ),
        if (rabbi != null) ...[
          const SizedBox(height: 8),
          Row(
            children: [
              IconButton(
                tooltip: 'תיקייה אחת למעלה',
                icon: const Icon(Icons.arrow_upward),
                onPressed: _folder.isEmpty
                    ? null
                    : () {
                        setState(() => _folder = _folder.sublist(0, _folder.length - 1));
                        unawaited(_loadSubfolders());
                      },
              ),
              Expanded(
                child: Text(
                  _folder.isEmpty ? '${rabbi.name} (תיקייה ראשית)' : '${rabbi.name} / ${_folder.join(' / ')}',
                ),
              ),
            ],
          ),
          if (_loadingSubfolders) const LinearProgressIndicator(),
          if (!_loadingSubfolders && _subfolders.isEmpty)
            const Padding(
              padding: EdgeInsets.all(8),
              child: Text('אין תתי תיקיות. השיעור יישלח לתיקייה הזו.'),
            ),
          for (final name in _subfolders)
            ListTile(
              dense: true,
              leading: const Icon(Icons.folder),
              title: Text(name),
              onTap: () {
                setState(() => _folder = [..._folder, name]);
                unawaited(_loadSubfolders());
              },
            ),
        ],
        const SizedBox(height: 16),
        TextField(
          controller: _note,
          maxLines: 3,
          maxLength: 2000,
          decoration: const InputDecoration(
            border: OutlineInputBorder(),
            labelText: 'הערה למאשר: פרטים על ההקלטה (לא חובה)',
          ),
        ),
        const SizedBox(height: 8),
        ListTile(title: const Text('קובץ'), subtitle: Text(_selectedFile == null ? '' : p.basename(_selectedFile!.path))),
        ListTile(title: const Text('שם אחרי האישור'), subtitle: Text(_finalFileName)),
        ListTile(
          title: const Text('חיתוך'),
          subtitle: Text(
            _hasTrim
                ? 'מתחילה: ${_cutStart.inSeconds} שניות, מהסוף: ${_cutEnd.inSeconds} שניות'
                : 'ללא',
          ),
        ),
        const Text('השיעור לא יוצג להורדה ולצפייה עד שהאחראי יאשר אותו.'),
        if (_message != null) Padding(padding: const EdgeInsets.all(8), child: Text(_message!)),
        if (_busy) const LinearProgressIndicator(),
        const SizedBox(height: 16),
        _navRow(
          onBack: () => setState(() => _step = 1),
          nextLabel: 'שלח לאחראי לאישור',
          onNext: rabbi == null ? null : _send,
        ),
      ],
    );
  }

  Widget _doneStep() {
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Icon(Icons.check_circle, size: 64, color: Colors.green),
          const SizedBox(height: 12),
          const Text('השיעור נשלח לאחראי ויופיע אחרי שיאושר.'),
          const SizedBox(height: 16),
          Wrap(
            spacing: 12,
            children: [
              FilledButton(onPressed: _startOver, child: const Text('שלח שיעור נוסף')),
              OutlinedButton(
                onPressed: () => Navigator.of(context).maybePop(),
                child: const Text('חזרה למסך הראשי'),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
