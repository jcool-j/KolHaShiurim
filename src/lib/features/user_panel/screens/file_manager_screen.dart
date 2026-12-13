import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:kol_hashiurim/core/database/database.dart';
import 'package:kol_hashiurim/core/providers/providers.dart';
import 'package:kol_hashiurim/features/uploader/wizard/device_file_browser.dart'
    show isAudioFile;
import 'package:kol_hashiurim/features/uploader/wizard/preview_player.dart';
import 'package:kol_hashiurim/models/app_user.dart';
import 'package:kol_hashiurim/utils/file_name_sanitizer.dart';
import 'package:kol_hashiurim/utils/managed_path_operations.dart';
import 'package:kol_hashiurim/features/user_panel/providers/user_panel_providers.dart';
import 'package:path/path.dart' as p;
import 'package:kol_hashiurim/utils/safe_subfolder.dart';

/// One folder the user is allowed to manage (#14).
class ManageableRoot {
  final Rabbi rabbi;
  final String relativePath; // '' means the rabbi's base folder
  const ManageableRoot._({required this.rabbi, required this.relativePath});

  String get absolutePath =>
      p.normalize(p.join(rabbi.targetPath, relativePath));

  String get identity => '${rabbi.id}:$absolutePath';

  String get label =>
      relativePath.isEmpty ? rabbi.name : '${rabbi.name} / $relativePath';
}

/// Builds the list of folders a user may manage from their permissions.
List<ManageableRoot> manageableRootsFor(List<UserPermissionInfo> permissions) {
  final roots = <ManageableRoot>[];
  for (final permission in permissions) {
    if (!permission.canManageFiles) continue;
    final specific = permission.specificPaths;
    if (specific.isEmpty || (specific.length == 1 && specific.single == null)) {
      roots.add(ManageableRoot._(rabbi: permission.rabbi, relativePath: ''));
      continue;
    }
    for (final rel in specific.whereType<String>()) {
      final clean = cleanSubfolder(rel);
      if (clean == null ||
          clean.isEmpty ||
          !clean.split('/').every(_isValidManagedName)) {
        continue;
      }
      final root = ManageableRoot._(
        rabbi: permission.rabbi,
        relativePath: clean,
      );
      if (p.isWithin(
            p.normalize(permission.rabbi.targetPath),
            root.absolutePath,
          ) &&
          !roots.any((entry) => entry.identity == root.identity)) {
        roots.add(root);
      }
    }
  }
  return roots;
}

bool _isValidManagedName(String name) =>
    !RegExp(r'[<>:"/\\|?*\x00-\x1f]').hasMatch(name) &&
    sanitizeFileName(name) == name &&
    !name.endsWith('.') &&
    !name.endsWith(' ');

/// Explorer-style initial selection: leave the final file extension intact.
TextEditingValue managedRenameEditingValue(
  String name, {
  required bool isFile,
}) {
  final extension = isFile ? p.extension(name) : '';
  return TextEditingValue(
    text: name,
    selection: TextSelection(
      baseOffset: 0,
      extentOffset: name.length - extension.length,
    ),
  );
}

/// File management screen for users with full read/write permission (#14):
/// browse the permitted folders, listen, create subfolders, rename and delete.
class FileManagerScreen extends ConsumerStatefulWidget {
  final List<ManageableRoot> roots;
  final VoidCallback? onBack;
  final VoidCallback? onAuthorizationLost;
  const FileManagerScreen({
    super.key,
    required this.roots,
    this.onBack,
    this.onAuthorizationLost,
  });

  @override
  ConsumerState<FileManagerScreen> createState() => _FileManagerScreenState();
}

class _FileManagerScreenState extends ConsumerState<FileManagerScreen> {
  ManageableRoot? _root;
  String _subPath = ''; // relative to _root.absolutePath
  List<FileSystemEntity> _entries = [];
  bool _loading = false;
  String? _error;
  int _loadId = 0;
  bool _authorizationLost = false;
  File? _preview;
  Timer? _previewPermissionTimer;
  int _previewRequest = 0;

  @override
  void initState() {
    super.initState();
    if (widget.roots.isNotEmpty) {
      _root = widget.roots.first;
      _refresh();
    }
  }

  @override
  void didUpdateWidget(covariant FileManagerScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!widget.roots.any((root) => root.identity == _root?.identity)) {
      _clearPreview();
    }
  }

  @override
  void dispose() {
    _clearPreview();
    super.dispose();
  }

  // Call inside setState (or a lifecycle method about to rebuild/unmount).
  void _clearPreview() {
    ++_previewRequest;
    _previewPermissionTimer?.cancel();
    _previewPermissionTimer = null;
    _preview = null;
  }

  bool _canOpenPreview(ManageableRoot root, File file) =>
      _root == root &&
      (ModalRoute.isCurrentOf(context) ?? true) &&
      !_authorizationLost &&
      widget.roots.any((grant) => grant.identity == root.identity) &&
      p.equals(p.dirname(file.path), p.normalize(_currentDir)) &&
      isAudioFile(file.path) &&
      _isDirectPath(root, file) &&
      FileSystemEntity.typeSync(file.path, followLinks: false) ==
          FileSystemEntityType.file;

  Future<void> _startPreview(File file) async {
    final root = _root;
    if (root == null) return;
    setState(_clearPreview);
    final request = _previewRequest;
    if (!await _mayManage(root, previewRequest: request) ||
        !mounted ||
        _previewRequest != request) {
      return;
    }
    if (!_canOpenPreview(root, file)) {
      _showMessage('הקובץ אינו זמין להאזנה בתיקייה זו.');
      return;
    }
    setState(() => _preview = file);
    // Manager and uploader use separate SQLite connections. A Drift stream
    // need not see an external permissions edit. Check only while a preview
    // is open, including while paused, and don't overlap slow reads.
    _schedulePreviewPermissionCheck(root, file, request);
  }

  bool _isCurrentPreview(ManageableRoot root, File file, int request) =>
      mounted &&
      _previewRequest == request &&
      _root == root &&
      _preview == file;

  void _schedulePreviewPermissionCheck(
    ManageableRoot root,
    File file,
    int request,
  ) {
    if (!_isCurrentPreview(root, file, request)) return;
    _previewPermissionTimer = Timer(const Duration(seconds: 2), () {
      _previewPermissionTimer = null;
      unawaited(_checkPreviewPermission(root, file, request));
    });
  }

  Future<void> _checkPreviewPermission(
    ManageableRoot root,
    File file,
    int request,
  ) async {
    if (!await _authorizePlayerOpen(root, file, request: request)) {
      if (_isCurrentPreview(root, file, request)) {
        setState(_clearPreview);
        _showMessage('הקובץ אינו זמין להאזנה בתיקייה זו.');
      }
      return;
    }
    // Schedule only after the read finishes. A closed or superseded preview
    // cannot touch the new preview or recreate a timer during teardown.
    _schedulePreviewPermissionCheck(root, file, request);
  }

  Future<bool> _authorizePlayerOpen(
    ManageableRoot root,
    File file, {
    required int request,
  }) async {
    if (!_isCurrentPreview(root, file, request)) return false;
    final allowed = await _mayManage(root, previewRequest: request);
    return allowed &&
        _isCurrentPreview(root, file, request) &&
        _canOpenPreview(root, file);
  }

  String get _currentDir =>
      _root == null ? '' : p.join(_root!.absolutePath, _subPath);

  bool _isWithinRoot(ManageableRoot root, String path) {
    final target = p.normalize(path);
    return p.equals(target, root.absolutePath) ||
        p.isWithin(root.absolutePath, target);
  }

  // Use the configured rabbi folder as the anchor. Below it, a resolved
  // path must match the expected path; do not follow links into other folders.
  bool _isDirectPath(ManageableRoot root, FileSystemEntity entity) {
    if (!_isWithinRoot(root, entity.path)) return false;
    try {
      final base = p.normalize(root.rabbi.targetPath);
      var current = p.normalize(entity.path);
      // Check every component at and below the administrator's configured
      // root, including junctions whose targets would resolve in the root.
      while (true) {
        if (!isOrdinaryManagedEntry(current)) return false;
        if (p.equals(current, base)) break;
        if (!p.isWithin(base, current)) return false;
        current = p.dirname(current);
      }
      final resolvedBase = Directory(base).resolveSymbolicLinksSync();
      final expected = p.normalize(
        p.join(resolvedBase, p.relative(entity.path, from: base)),
      );
      return p.equals(expected, p.normalize(entity.resolveSymbolicLinksSync()));
    } on FileSystemException {
      return false;
    }
  }

  Future<bool> _mayManage(ManageableRoot root, {int? previewRequest}) async {
    bool stillCurrent() =>
        mounted &&
        !_authorizationLost &&
        _root == root &&
        (previewRequest == null || previewRequest == _previewRequest);
    if (!stillCurrent()) return false;
    try {
      final auth = ref.read(authStateProvider);
      final userId = auth.mapOrNull(user: (session) => session.user.id);
      if (userId != null) {
        final grants = await ref
            .read(databaseProvider)
            .currentUploadPermissions(userId);
        if (!stillCurrent()) return false;
        if (ref.read(authStateProvider) == auth &&
            manageableRootsFor(grants).any(
              (grant) => grant.identity == root.identity,
            )) {
          return true;
        }
      }
    } catch (_) {
      // A failed read, including a provider scope that has been disposed,
      // cannot grant access. The active preview is cleared below.
    }
    if (!stillCurrent()) return false;
    // Separate manager/uploader connections can leave the permission stream
    // stale. Clear what is displayed before asking it for a fresh snapshot.
    ++_loadId;
    setState(() {
      _clearPreview();
      _authorizationLost = true;
      _root = null;
      _entries = [];
      _loading = false;
      _error = 'אין עוד הרשאה לניהול התיקייה.';
    });
    ref.invalidate(fileManagementPermissionsProvider);
    widget.onAuthorizationLost?.call();
    return false;
  }

  Future<void> _refresh() async {
    final root = _root;
    if (root == null) return;
    final dir = Directory(_currentDir);
    final loadId = ++_loadId;
    setState(() {
      _clearPreview();
      _entries = [];
      _loading = true;
      _error = null;
    });
    try {
      final permitted = await _mayManage(root);
      if (!mounted || loadId != _loadId) return;
      if (!permitted || !_isDirectPath(root, dir)) {
        setState(() {
          _loading = false;
          _error = 'התיקייה לא נמצאה או שאינה זמינה לניהול.';
        });
        return;
      }
      final entries = await dir
          .list(followLinks: false)
          .where(
            (entity) =>
                (entity is File || entity is Directory) &&
                isOrdinaryManagedEntry(entity.path),
          )
          .toList();
      entries.sort((a, b) {
        final aIsDir = a is Directory;
        final bIsDir = b is Directory;
        if (aIsDir != bIsDir) return aIsDir ? -1 : 1;
        return p
            .basename(a.path)
            .toLowerCase()
            .compareTo(p.basename(b.path).toLowerCase());
      });
      if (!mounted || loadId != _loadId) return;
      setState(() {
        _entries = entries;
        _loading = false;
      });
    } catch (e, st) {
      if (!mounted || loadId != _loadId) return;
      ref
          .read(logServiceProvider)
          .logError('Failed to list ${dir.path}', e, st);
      setState(() {
        _loading = false;
        _error = 'שגיאה בקריאת התיקייה.';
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
    if (!_isDirectPath(_root!, dir)) return;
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
    final root = _root;
    final directory = Directory(_currentDir);
    if (root == null) return;
    setState(_clearPreview);
    final name = await _promptText(title: 'תיקייה חדשה', label: 'שם התיקייה');
    if (!mounted || name == null || name.trim().isEmpty) return;
    final logService = ref.read(logServiceProvider);
    final safeName = name.trim();
    if (!_isValidManagedName(safeName)) {
      _showMessage('שם התיקייה אינו חוקי');
      return;
    }
    final newDir = Directory(p.join(directory.path, safeName));
    if (!await _mayManage(root)) return;
    if (!_isDirectPath(root, directory) || !_isWithinRoot(root, newDir.path)) {
      _showMessage('לא ניתן לאמת הרשאה או גישה לתיקייה.');
      return;
    }
    try {
      await newDir.create();
      logService.logUserActivity('User created folder: ${newDir.path}');
      if (mounted) _refresh();
    } catch (e, st) {
      logService.logError('Failed to create folder ${newDir.path}', e, st);
      _showMessage('שגיאה ביצירת התיקייה: $e');
    }
  }

  Future<void> _rename(FileSystemEntity entity) async {
    final root = _root;
    if (root == null) return;
    setState(_clearPreview);
    final oldName = p.basename(entity.path);
    final name = await _promptText(
      title: 'שינוי שם',
      label: 'שם חדש',
      initial: managedRenameEditingValue(oldName, isFile: entity is File),
    );
    if (!mounted ||
        name == null ||
        name.trim().isEmpty ||
        name.trim() == oldName) {
      return;
    }
    final logService = ref.read(logServiceProvider);
    final safeName = name.trim();
    if (!_isValidManagedName(safeName)) {
      _showMessage('השם אינו חוקי');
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
    if (!await _mayManage(root)) return;
    if (!_isDirectPath(root, entity) || !_isWithinRoot(root, newPath)) {
      _showMessage('לא ניתן לאמת הרשאה או גישה לתיקייה.');
      return;
    }
    try {
      if (!renameManagedEntryWithoutReplacing(entity.path, newPath)) {
        _showMessage('כבר קיים קובץ או תיקייה בשם זה');
        return;
      }
      logService.logUserActivity('User renamed ${entity.path} to $newPath');
      if (mounted) _refresh();
    } catch (e, st) {
      logService.logError('Failed to rename ${entity.path}', e, st);
      _showMessage('שגיאה בשינוי השם: $e');
    }
  }

  Future<void> _delete(FileSystemEntity entity) async {
    final root = _root;
    if (root == null) return;
    setState(_clearPreview);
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
    if (!mounted || confirmed != true) return;
    if (!await _mayManage(root)) return;
    if (!_isDirectPath(root, entity)) {
      _showMessage('לא ניתן לאמת הרשאה או גישה לתיקייה.');
      return;
    }
    final logService = ref.read(logServiceProvider);
    try {
      await entity.delete(recursive: isDir);
      logService.logUserActivity('User deleted ${entity.path}');
      if (mounted) _refresh();
    } catch (e, st) {
      logService.logError('Failed to delete ${entity.path}', e, st);
      _showMessage('שגיאה במחיקה: $e');
    }
  }

  Future<String?> _promptText({
    required String title,
    required String label,
    TextEditingValue? initial,
  }) => showDialog<String>(
    context: context,
    builder: (context) =>
        _ManagedTextDialog(title: title, label: label, initial: initial),
  );

  void _showMessage(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text(message)));
  }

  @override
  Widget build(BuildContext context) {
    ref.listen(authStateProvider, (previous, next) {
      if (previous != next) setState(_clearPreview);
    });
    final theme = Theme.of(context);
    final isCurrent = ModalRoute.isCurrentOf(context) ?? true;
    if (!isCurrent && _preview != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && ModalRoute.isCurrentOf(context) == false) {
          setState(_clearPreview);
        }
      });
    }
    final preview = isCurrent ? _preview : null;
    final previewRequest = _previewRequest;
    final root = _root;
    return Scaffold(
      appBar: AppBar(
        title: const Text('ניהול קבצים'),
        leading: widget.onBack == null
            ? null
            : BackButton(
                onPressed: () {
                  setState(_clearPreview);
                  widget.onBack?.call();
                },
              ),
        actions: [
          IconButton(
            icon: const Icon(Icons.create_new_folder_outlined),
            tooltip: 'תיקייה חדשה',
            onPressed: _root == null || _loading || _error != null
                ? null
                : _createFolder,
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
                for (final root
                    in _authorizationLost
                        ? const <ManageableRoot>[]
                        : widget.roots)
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
                if (preview != null && root != null)
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 12),
                    child: Column(
                      children: [
                        Row(
                          children: [
                            Expanded(
                              child: Text(
                                'האזנה: \u2066${p.basename(preview.path)}\u2069',
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                            IconButton(
                              icon: const Icon(Icons.close),
                              tooltip: 'סגירת האזנה',
                              onPressed: () => setState(_clearPreview),
                            ),
                          ],
                        ),
                        PreviewPlayer(
                          key: ObjectKey(preview),
                          file: preview,
                          readOnlyFile: true,
                          beforeOpenFile: () => _authorizePlayerOpen(
                            root,
                            preview,
                            request: previewRequest,
                          ),
                          onPlaybackFailure: (reason) => unawaited(
                            ref.read(logServiceProvider).logWarning(
                              'Managed audio preview: $reason',
                            ),
                          ),
                        ),
                        const Divider(height: 1),
                      ],
                    ),
                  ),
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
                                  if (entity is File &&
                                      isAudioFile(entity.path))
                                    IconButton(
                                      icon: const Icon(
                                        Icons.headphones_outlined,
                                      ),
                                      tooltip: 'האזנה לשיעור',
                                      onPressed: () => _startPreview(entity),
                                    ),
                                  IconButton(
                                    icon: const Icon(Icons.edit_outlined),
                                    tooltip: canRenameManagedEntry
                                        ? 'שינוי שם'
                                        : 'שינוי שם זמין רק ב-Windows',
                                    onPressed: canRenameManagedEntry
                                        ? () => _rename(entity)
                                        : null,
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

class _ManagedTextDialog extends StatefulWidget {
  const _ManagedTextDialog({
    required this.title,
    required this.label,
    this.initial,
  });

  final String title;
  final String label;
  final TextEditingValue? initial;

  @override
  State<_ManagedTextDialog> createState() => _ManagedTextDialogState();
}

class _ManagedTextDialogState extends State<_ManagedTextDialog> {
  late final _controller = TextEditingController.fromValue(widget.initial);

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(widget.title),
    content: TextField(
      controller: _controller,
      autofocus: true,
      // Desktop TextField otherwise replaces the preset selection on autofocus.
      selectAllOnFocus: false,
      decoration: InputDecoration(labelText: widget.label),
      onSubmitted: (value) => Navigator.of(context).pop(value),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.of(context).pop(),
        child: const Text('ביטול'),
      ),
      FilledButton(
        onPressed: () => Navigator.of(context).pop(_controller.text),
        child: const Text('אישור'),
      ),
    ],
  );
}
