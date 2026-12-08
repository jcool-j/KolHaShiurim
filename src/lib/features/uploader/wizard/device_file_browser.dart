import 'dart:io';

import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;
import 'package:kol_hashiurim/services/file_service.dart';

/// True for audio files. Documents are never converted or trimmed.
bool isAudioFile(String path) =>
    _audioExtensions.contains(p.extension(path).toLowerCase());

const _audioExtensions = {
  '.mp3',
  '.wav',
  '.m4a',
  '.flac',
  '.aac',
  '.ogg',
  '.wma',
  '.aiff',
  '.alac',
  '.amr',
  '.opus',
};

/// File browser that cannot leave [rootPath] (the connected device). It lists
/// folders and audio files and reports the file the user taps.
class DeviceFileBrowser extends StatefulWidget {
  const DeviceFileBrowser({
    super.key,
    required this.rootPath,
    required this.startPath,
    required this.selected,
    required this.onSelected,
    this.includeDocuments = false,
  });

  final String rootPath;
  final String startPath;
  final File? selected;
  final ValueChanged<File> onSelected;
  final bool includeDocuments;

  @override
  State<DeviceFileBrowser> createState() => _DeviceFileBrowserState();
}

class _DeviceFileBrowserState extends State<DeviceFileBrowser> {
  late String _current;
  List<FileSystemEntity> _entries = const [];
  String? _error;
  int _loadId = 0;

  @override
  void initState() {
    super.initState();
    _current = _isInsideRoot(widget.startPath)
        ? widget.startPath
        : widget.rootPath;
    _load();
  }

  bool _isInsideRoot(String path) {
    final root = p.normalize(widget.rootPath);
    final candidate = p.normalize(path);
    return p.equals(root, candidate) || p.isWithin(root, candidate);
  }

  Future<void> _load() async {
    final loadId = ++_loadId;
    try {
      var dir = Directory(_current);
      if (!await dir.exists()) {
        dir = Directory(widget.rootPath);
      }
      final items = <FileSystemEntity>[];
      await for (final entity in dir.list(followLinks: false)) {
        final name = p.basename(entity.path);
        if (name.startsWith('.') || name.startsWith(r'$')) continue;
        if (entity is Directory) {
          items.add(entity);
        } else if (entity is File &&
            (_audioExtensions.contains(p.extension(entity.path).toLowerCase()) ||
                (widget.includeDocuments &&
                    documentExtensions.contains(
                      p.extension(entity.path).toLowerCase(),
                    )))) {
          items.add(entity);
        }
      }
      items.sort((a, b) {
        if (a is Directory && b is! Directory) return -1;
        if (a is! Directory && b is Directory) return 1;
        return p
            .basename(a.path)
            .toLowerCase()
            .compareTo(p.basename(b.path).toLowerCase());
      });
      if (!mounted || loadId != _loadId) return;
      setState(() {
        _current = dir.path;
        _entries = items;
        _error = null;
      });
    } catch (e) {
      if (!mounted || loadId != _loadId) return;
      setState(() {
        _entries = const [];
        _error = 'לא ניתן לקרוא את התיקייה';
      });
    }
  }

  bool get _atRoot =>
      p.equals(p.normalize(_current), p.normalize(widget.rootPath));

  void _open(String path) {
    if (!_isInsideRoot(path)) return;
    setState(() {
      _current = path;
      _entries = const [];
      _error = null;
    });
    _load();
  }

  @override
  Widget build(BuildContext context) {
    final relative = _atRoot
        ? '/'
        : '/${p.relative(_current, from: widget.rootPath).replaceAll(r'\', '/')}';
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            IconButton(
              icon: const Icon(Icons.arrow_upward),
              tooltip: 'תיקייה למעלה',
              onPressed: _atRoot ? null : () => _open(p.dirname(_current)),
            ),
            IconButton(
              icon: const Icon(Icons.refresh),
              tooltip: 'רענן',
              onPressed: _load,
            ),
            Expanded(
              child: Text(
                'בהתקן: $relative',
                overflow: TextOverflow.ellipsis,
                textDirection: TextDirection.ltr,
              ),
            ),
          ],
        ),
        const Divider(height: 1),
        Expanded(
          child: _error != null
              ? Center(child: Text(_error!))
              : _entries.isEmpty
              ? const Center(child: Text('אין כאן קבצי שמע'))
              : ListView.builder(
                  itemCount: _entries.length,
                  itemBuilder: (context, index) {
                    final entity = _entries[index];
                    final isDir = entity is Directory;
                    final isSelected =
                        !isDir && widget.selected?.path == entity.path;
                    return ListTile(
                      dense: true,
                      selected: isSelected,
                      leading: Icon(isDir ? Icons.folder : Icons.audiotrack),
                      title: Text(p.basename(entity.path)),
                      onTap: () {
                        if (entity is Directory) {
                          _open(entity.path);
                        } else if (entity is File) {
                          widget.onSelected(entity);
                        }
                      },
                    );
                  },
                ),
        ),
      ],
    );
  }
}
