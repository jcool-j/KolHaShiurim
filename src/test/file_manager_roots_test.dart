import 'package:flutter_test/flutter_test.dart';
import 'package:kol_hashiurim/core/database/database.dart';
import 'package:kol_hashiurim/features/user_panel/screens/file_manager_screen.dart';
import 'package:path/path.dart' as path;

Rabbi rabbi(int id, String name) =>
    Rabbi(id: id, name: name, targetPath: '/base/$name');

void main() {
  test('manageableRootsFor skips upload-only permissions', () {
    final roots = manageableRootsFor([
      UserPermissionInfo(
        rabbi: rabbi(1, 'A'),
        specificPaths: const [],
        canManageFiles: false,
      ),
    ]);
    expect(roots, isEmpty);
  });

  test('manageableRootsFor exposes the base folder without path limits', () {
    final roots = manageableRootsFor([
      UserPermissionInfo(
        rabbi: rabbi(1, 'A'),
        specificPaths: const [],
        canManageFiles: true,
      ),
    ]);
    expect(roots.single.relativePath, '');
    expect(roots.single.absolutePath, path.normalize('/base/A'));
  });

  test('manageableRootsFor maps each specific path to a root', () {
    final roots = manageableRootsFor([
      UserPermissionInfo(
        rabbi: rabbi(1, 'A'),
        specificPaths: const ['weekly', '  ', 'special/shabbat'],
        canManageFiles: true,
      ),
      UserPermissionInfo(
        rabbi: rabbi(2, 'B'),
        specificPaths: const [],
        canManageFiles: false,
      ),
    ]);
    expect(roots.map((r) => r.relativePath), ['weekly', 'special/shabbat']);
    expect(
      roots.last.absolutePath,
      path.normalize(path.join('/base/A', 'special/shabbat')),
    );
  });

  test('blank or invalid stored restrictions never grant the base folder', () {
    final roots = manageableRootsFor([
      UserPermissionInfo(
        rabbi: rabbi(1, 'A'),
        specificPaths: const ['.', '  '],
        canManageFiles: true,
      ),
    ]);
    expect(roots, isEmpty);
  });

  test('the database-wide grant marker exposes the base folder', () {
    final roots = manageableRootsFor([
      UserPermissionInfo(
        rabbi: rabbi(1, 'A'),
        specificPaths: const [null],
        canManageFiles: true,
      ),
    ]);
    expect(roots.single.relativePath, isEmpty);
  });
}
