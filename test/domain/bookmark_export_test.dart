import 'package:cassette/domain/bookmark_export.dart';
import 'package:cassette/domain/models.dart';
import 'package:flutter_test/flutter_test.dart';

final marks = [
  const Bookmark(id: '1', bookId: 'b', time: Duration(minutes: 1, seconds: 5), label: 'Great quote', color: BookmarkColor.red, note: 'Line one\nLine two'),
  const Bookmark(id: '2', bookId: 'b', time: Duration(hours: 1, minutes: 2, seconds: 3), label: 'Plain'),
];

void main() {
  test('plain text, as the Swift app', () {
    expect(exportNotes(marks, NotesFormat.plainText),
        'Bookmark Notes\n==============\n\n🔴 [1:05] Great quote\nLine one\nLine two\n\n🔖 [1:02:03] Plain\n\n');
  });

  test('markdown, as the Swift app', () {
    final md = exportNotes(marks, NotesFormat.markdown, bookTitle: 'Dune');
    expect(md, startsWith('# Bookmark Notes: Dune\n\n## 🔴 Great quote\n\n**Time:** `1:05`  \n**Color:** Red\n\nLine one\nLine two\n\n---\n\n'));
    expect(md, contains('**Color:** Default'));
  });

  test('rich text: colors, paragraphs, and emoji as RTF unicode escapes', () {
    final rtf = exportNotes(marks, NotesFormat.richText);
    expect(rtf, startsWith(r'{\rtf1\ansi\deff0'));
    expect(rtf, endsWith('}'));
    expect(rtf, contains(r'\cf1\b \fs26 '), reason: 'red is colour 1');
    expect(rtf, contains(r'\cf8\b \fs26 '), reason: 'default is colour 8');
    expect(rtf, contains('Line one\\par\nLine two'));
    // 🔴 U+1F534 is the surrogate pair D83D DD34, written signed.
    expect(rtf, contains(r'\u-10179?\u-8908?'));
    expect(RegExp(r'[^\x00-\x7F]').hasMatch(rtf), isFalse, reason: 'pure ASCII, so any RTF reader opens it');
  });

  test('rtfEscape', () {
    expect(rtfEscape(r'a\b{c}'), r'a\\b\{c\}');
    expect(rtfEscape('é'), r'\u233?');
  });
}
