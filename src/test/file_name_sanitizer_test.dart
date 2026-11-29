import 'package:flutter_test/flutter_test.dart';
import 'package:kol_hashiurim/utils/file_name_sanitizer.dart';

void main() {
  test('sanitizeFileName trims and removes trailing dots/spaces', () {
    final result = sanitizeFileName('  lesson name.  ');
    expect(result, 'lesson name');
  });

  test('sanitizeFileName removes path separators', () {
    final result = sanitizeFileName('bad/name.mp3');
    expect(result, 'badname.mp3');
  });

  test('sanitizeFileName strips control characters', () {
    final result = sanitizeFileName('bad\u0000name.mp3');
    expect(result, 'badname.mp3');
  });

  test('sanitizeFileName returns fallback for empty', () {
    final result = sanitizeFileName('   ', fallback: 'fallback');
    expect(result, 'fallback');
  });

  test('sanitizeFileName returns fallback when sanitization empties input', () {
    final result = sanitizeFileName('////', fallback: 'fallback');
    expect(result, 'fallback');
  });

  test('sanitizeFileName preserves prefixes when separators are present', () {
    final result = sanitizeFileName('01 - Intro/Part 1.mp3');
    expect(result, '01 - IntroPart 1.mp3');
  });

  test('sanitizeFileName handles mixed issues', () {
    final result = sanitizeFileName('  01/Intro\u0000.  ');
    expect(result, '01Intro');
  });

  test('sanitizeFileName returns fallback for Windows reserved names', () {
    expect(sanitizeFileName('CON.mp3', fallback: 'fallback'), 'fallback');
    expect(sanitizeFileName('nul', fallback: 'fallback'), 'fallback');
    expect(sanitizeFileName('PRN.mp3', fallback: 'fallback'), 'fallback');
    expect(sanitizeFileName('Com1.mp3', fallback: 'fallback'), 'fallback');
    expect(sanitizeFileName('lpt9.mp3', fallback: 'fallback'), 'fallback');
  });

  test('sanitizeFileName keeps names that only start with a reserved word', () {
    expect(sanitizeFileName('concert.mp3'), 'concert.mp3');
    expect(sanitizeFileName('comfort.mp3'), 'comfort.mp3');
    expect(sanitizeFileName('nullify.mp3'), 'nullify.mp3');
  });

  test('sanitizeFileName truncates names over 200 chars and keeps extension',
      () {
    final result = sanitizeFileName('${'a' * 250}.mp3');
    expect(result.length, 200);
    expect(result.endsWith('.mp3'), isTrue);
  });

  test('sanitizeFileName truncates long names without an extension', () {
    final result = sanitizeFileName('b' * 300);
    expect(result.length, 200);
  });
}
