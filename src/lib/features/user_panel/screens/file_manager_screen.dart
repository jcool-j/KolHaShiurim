import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:kol_hashiurim/core/database/database.dart';
import 'package:kol_hashiurim/core/providers/providers.dart';
import 'package:path/path.dart' as p;
import 'package:kol_hashiurim/utils/safe_subfolder.dart';

/// One folder the user is allowed to manage (#14).
class ManageableRoot {
  final Rabbi rabbi;
  final String relativePath; // '' means the rabbi's base folder
  const ManageableRoot({required this.rabbi, required this.relativePath});

  /// Never leaves the rabbi's folder, even when the stored subfolder is bad.
  String get absolutePath => relativePath.isEmpty
      ? rabbi.targetPath
      : (joinInside(rabbi.targetPath, relativePath) ?? rabbi.targetPath);

  String get label =>
      relativePath.isEmpty ? rabbi.name : '${rabbi.name} / $relativePath';
}

/// Builds the list of folders a user may manage from their permissions.
List<ManageableRoot> manageableRootsFor(List<UserPermissionInfo> permissions) {
  final roots = <ManageableRoot>[];
  for (final permission in permissions) {
    if (!permission.canManageFiles) continue;
    final specific = permission.specificPaths
        .whereType<String>()
        .map((s) => s.trim())
        .where((s) => s.isNotEmpty)
        .toList();
    if (specific.isEmpty) {
      roots.add(ManageableRoot(rabbi: permission.rabbi, relativePath: ''));
    } else {
      for (final rel in specific) {
        roots.add(ManageableRoot(rabbi: permission.rabbi, relativePath: rel));
      }
    }
  }
  return roots;
}

/// File management screen for users with full read/write permission (#14):
/// browse the permitted folders, create subfolders, rename and delete.
class FileManagerScreen extends ConsumerStatefulWidget {
  final List<ManageableRoot> roots;
  const FileManagerScreen({super.key, required this.roots});

  @override
  ConsumerState<FileManagerScreen> createState() => _FileManagerScreenState();
}

class _FileManagerScreenState extends ConsumerState<FileManagerScreen> {
  ManageableRoot? _root;
  String _subPath = ''; // relative to _root.absolutePath
  List<FileSystemEntity> _entries = [];
  bool _loading = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    if (widget.roots.isNotEmpty) {
      _root = widget.roots.first;
      _refresh();
    }
  }

  String get _currentDir =>
      _root == null ? '' : p.join(_root!.absolutePath, _subPath);

  bool _isWithinRoot(String path) {
    final root = p.normalize(_root!.absolutePath);
    final target = p.normalize(path);
    return target == root || p.isWithin(root, target);
  }

  Future<void> _refresh() async {
    if (_root == null) return;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final dir = Directory(_currentDir);
      if (!await dir.exists()) {
        setState(() {
          _entries = [];
          _loading = false;
          _error = 'התיקייה לא נמצאה: $_currentDir';
        });
        return;
      }
      final entries = await dir.list().toList();
      entries.sort((a, b) {
        final aIsDir = a is Directory;
        final bIsDir = b is Directory;
        if (aIsDir != bIsDir) return aIsDir ? -1 : 1;
        return p
            .basename(a.path)
            .toLowerCase()
            .compareTo(p.basename(b.path).toLowerCase());
      });
      setState(() {
        _entries = entries;
        _loading = false;
      });
    } catch (e, st) {
      ref
          .read(logServiceProvider)
          .logError('Failed to list $_currentDir', e, st);
      setState(() {
        _loading = false;
        _error = 'שגיאה בקריאת התיקייה: $e';
      });
    }
  }

  void _openRoot(ManageableRoot root) {
    setState(() {
      _root = root;
      _subPath = '';
    });
    _refresh();
  }

  void _openFolder(Directory dir) {
    final rel = p.relative(dir.path, from: _root!.absolutePath);
    if (!_isWithinRoot(dir.path)) return;
    setState(() => _subPath = rel == '.' ? '' : rel);
    _refresh();
  }

  void _goUp() {
    if (_subPath.isEmpty) return;
    setState(
      () => _subPath = p.dirname(_subPath) == '.' ? '' : p.dirname(_subPath),
    );
    _refresh();
  }

  Future<void> _createFolder() async {
    final name = await _promptText(title: 'תיקייה חדשה', label: 'שם התיקייה');
    if (name == null || name.trim().isEmpty || _root == null) return;
    final logService = ref.read(logServiceProvider);
    final safeName = name.trim();
    if (safeName.contains('/') || safeName.contains('\\')) {
      _showMessage('שם התיקייה אינו יכול לכלול לוכסנים');
      return;
    }
    final newDir = Directory(p.join(_currentDir, safeName));
    if (!_isWithinRoot(newDir.path)) return;
    try {
      await newDir.create();
      logService.logUserActivity('User created folder: ${newDir.path}');
      _refresh();
    } catch (e, st) {
      logService.logError('Failed to create folder ${newDir.path}', e, st);
      _showMessage('שגיאה ביצירת התיקייה: $e');
    }
  }

  Future<void> _rename(FileSystemEntity entity) async {
    final oldName = p.basename(entity.path);
    final name = await _promptText(
      title: 'שינוי שם',
      label: 'שם חדש',
      initial: oldName,
    );
    if (name == null || name.trim().isEmpty || name.trim() == oldName) return;
    final logService = ref.read(logServiceProvider);
    final safeName = name.trim();
    if (safeName.contains('/') || safeName.contains('\\')) {
      _showMessage('השם אינו יכול לכלול לוכסנים');
      return;
    }
    // Windows rejects these characters and trailing dots/spaces in file names.
    if (RegExp(r'[<>:|?*\x00-\x1f"]').hasMatch(safeName) ||
        safeName.endsWith('.') ||
        safeName.endsWith(' ')) {
      _showMessage('השם מכיל תווים לא חוקיים או מסתיים בנקודה/רווח');
      return;
    }
    // A file must keep its original extension, otherwise it disappears from
    // extension-filtered lists or lies about its real format.
    if (entity is File) {
      final oldExt = p.extension(oldName).toLowerCase();
      if (oldExt.isNotEmpty && p.extension(safeName).toLowerCase() != oldExt) {
        _showMessage('יש לשמור על סיומת הקובץ המקורית ($oldExt)');
        return;
      }
    }
    final newPath = p.join(p.dirname(entity.path), safeName);
    if (!_isWithinRoot(newPath)) return;
    // On Windows Dart's rename silently replaces an existing file, which
    // would delete the other lesson. Block unless this is the same entity
    // renamed in letter case only (the file system is case-insensitive).
    final isCaseOnlyChange = safeName.toLowerCase() == oldName.toLowerCase();
    if (!isCaseOnlyChange &&
        FileSystemEntity.typeSync(newPath) != FileSystemEntityType.notFound) {
      _showMessage('כבר קיים קובץ או תיקייה בשם זה');
      return;
    }
    try {
      await entity.rename(newPath);
      logService.logUserActivity('User renamed ${entity.path} to $newPath');
      _refresh();
    } catch (e, st) {
      logService.logError('Failed to rename ${entity.path}', e, st);
      _showMessage('שגיאה בשינוי השם: $e');
    }
  }

  Future<void> _delete(FileSystemEntity entity) async {
    final name = p.basename(entity.path);
    final isDir = entity is Directory;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(isDir ? 'מחיקת תיקייה' : 'מחיקת קובץ'),
        content: Text(
          isDir
              ? 'התיקייה "$name" וכל תוכנה יימחקו לצמיתות. להמשיך?'
              : 'הקובץ "$name" יימחק לצמיתות. להמשיך?',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('ביטול'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: Theme.of(context).colorScheme.error,
            ),
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('מחיקה'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    final logService = ref.read(logServiceProvider);
    try {
      await entity.delete(recursive: isDir);
      logService.logUserActivity('User deleted ${entity.path}');
      _refresh();
    } catch (e, st) {
      logService.logError('Failed to delete ${entity.path}', e, st);
      _showMessage('שגיאה במחיקה: $e');
    }
  }

  Future<String?> _promptText({
    required String title,
    required String label,
    String? initial,
  }) {
    final controller = TextEditingController(text: initial);
    return showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(title),
        content: TextField(
          controller: controller,
          autofocus: true,
          decoration: InputDecoration(labelText: label),
          onSubmitted: (value) => Navigator.of(context).pop(value),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('ביטול'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(controller.text),
            child: const Text('אישור'),
          ),
        ],
      ),
    );
  }

  void _showMessage(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text(message)));
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(
        title: const Text('ניהול קבצים'),
        actions: [
          IconButton(
            icon: const Icon(Icons.create_new_folder_outlined),
            tooltip: 'תיקייה חדשה',
            onPressed: _root == null ? null : _createFolder,
          ),
          IconButton(
            icon: const Icon(Icons.refresh),
            tooltip: 'רענון',
            onPressed: _root == null ? null : _refresh,
          ),
        ],
      ),
      body: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 260,
            child: ListView(
              children: [
                Padding(
                  padding: const EdgeInsets.all(12),
                  child: Text(
                    'תיקיות מורשות',
                    style: theme.textTheme.titleSmall,
                  ),
                ),
                for (final root in widget.roots)
                  ListTile(
                    selected: root == _root,
                    leading: const Icon(Icons.folder_shared_outlined),
                    title: Text(root.rabbi.name),
                    subtitle: root.relativePath.isEmpty
                        ? const Text('כל התיקייה')
                        : Text(
                            root.relativePath,
                            textDirection: TextDirection.ltr,
                            textAlign: TextAlign.right,
                          ),
                    onTap: () => _openRoot(root),
                  ),
              ],
            ),
          ),
          const VerticalDivider(width: 1),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 8,
                  ),
                  child: Row(
                    children: [
                      IconButton(
                        icon: const Icon(Icons.arrow_upward),
                        tooltip: 'תיקיית אב',
                        onPressed: _subPath.isEmpty ? null : _goUp,
                      ),
                      Expanded(
                        child: Text(
                          _root == null
                              ? ''
                              : _subPath.isEmpty
                              ? _root!.label
                              : '${_root!.label} / $_subPath',
                          style: theme.textTheme.titleSmall,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                    ],
                  ),
                ),
                const Divider(height: 1),
                Expanded(
                  child: _loading
                      ? const Center(child: CircularProgressIndicator())
                      : _error != null
                      ? Center(child: Text(_error!))
                      : _entries.isEmpty
                      ? const Center(child: Text('התיקייה ריקה'))
                      : ListView.builder(
                          itemCount: _entries.length,
                          itemBuilder: (context, index) {
                            final entity = _entries[index];
                            final isDir = entity is Directory;
                            final name = p.basename(entity.path);
                            return ListTile(
                              leading: Icon(
                                isDir
                                    ? Icons.folder_outlined
                                    : Icons.insert_drive_file_outlined,
                              ),
                              title: Text(name),
                              onTap: isDir ? () => _openFolder(entity) : null,
                              trailing: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  IconButton(
                                    icon: const Icon(Icons.edit_outlined),
                                    tooltip: 'שינוי שם',
                                    onPressed: () => _rename(entity),
                                  ),
                                  IconButton(
                                    icon: const Icon(Icons.delete_outline),
                                    tooltip: 'מחיקה',
                                    onPressed: () => _delete(entity),
                                  ),
                                ],
                              ),
                            );
                          },
                        ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
