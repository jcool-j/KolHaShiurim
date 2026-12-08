import 'package:path/path.dart' as p;

/// Cleans a subfolder that is stored relative to a rabbi's folder.
///
/// Returns the normalized relative path with '/' separators, an empty string
/// for the folder itself, or null when the value could leave the rabbi's
/// folder (absolute path, drive letter, '..').
String? cleanSubfolder(String raw) {
  final value = raw.trim().replaceAll(r'\', '/');
  if (value.isEmpty) return '';
  if (value.startsWith('/') || value.contains(':')) return null;
  final normalized = p.posix.normalize(value);
  if (normalized == '.') return '';
  if (normalized == '..' || normalized.startsWith('../')) return null;
  return normalized;
}

/// Joins [base] and [relative] and returns null unless the result stays
/// inside [base].
String? joinInside(String base, String relative) {
  final cleaned = cleanSubfolder(relative);
  if (cleaned == null) return null;
  final root = p.normalize(base);
  final joined = p.normalize(p.join(root, cleaned));
  return p.equals(root, joined) || p.isWithin(root, joined) ? joined : null;
}
