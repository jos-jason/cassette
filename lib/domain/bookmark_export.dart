import 'models.dart';

/// Bookmark notes as text, in the Swift app's three export formats.

enum NotesFormat {
  plainText('Plain text', 'txt', 'text/plain'),
  markdown('Markdown', 'md', 'text/markdown'),
  richText('Rich text', 'rtf', 'application/rtf');

  const NotesFormat(this.label, this.extension, this.mimeType);
  final String label;
  final String extension;
  final String mimeType;
}

String exportNotes(List<Bookmark> bookmarks, NotesFormat format, {String? bookTitle}) => switch (format) {
      NotesFormat.plainText => _plain(bookmarks, bookTitle),
      NotesFormat.markdown => _markdown(bookmarks, bookTitle),
      NotesFormat.richText => _rtf(bookmarks, bookTitle),
    };

/// The Swift app's color emoji (the default color has none).
String bookmarkEmoji(BookmarkColor c) => switch (c) {
      BookmarkColor.red => '🔴',
      BookmarkColor.orange => '🟠',
      BookmarkColor.yellow => '🟡',
      BookmarkColor.green => '🟢',
      BookmarkColor.blue => '🔵',
      BookmarkColor.purple => '🟣',
      BookmarkColor.pink => '🩷',
      BookmarkColor.defaultColor => '🔖',
    };

/// "1:02:03" or "2:03".
String bookmarkTime(Duration d) {
  final t = d.inSeconds, h = t ~/ 3600, m = t % 3600 ~/ 60, s = t % 60;
  String two(int n) => n.toString().padLeft(2, '0');
  return h > 0 ? '$h:${two(m)}:${two(s)}' : '$m:${two(s)}';
}

String _capitalized(String s) => s.isEmpty ? s : s[0].toUpperCase() + s.substring(1);

String _plain(List<Bookmark> bookmarks, String? title) {
  final heading = title == null ? 'Bookmark Notes' : 'Bookmark Notes: $title';
  final b = StringBuffer('$heading\n${'=' * heading.length}\n\n');
  for (final m in bookmarks) {
    b.write('${bookmarkEmoji(m.color)} [${bookmarkTime(m.time)}] ${m.label}\n');
    if (m.note.isNotEmpty) b.write('${m.note}\n');
    b.write('\n');
  }
  return b.toString();
}

String _markdown(List<Bookmark> bookmarks, String? title) {
  final b = StringBuffer('# Bookmark Notes${title == null ? '' : ': $title'}\n\n');
  for (final m in bookmarks) {
    b.write('## ${bookmarkEmoji(m.color)} ${m.label}\n\n');
    b.write('**Time:** `${bookmarkTime(m.time)}`  \n');
    b.write('**Color:** ${_capitalized(m.color.storageName)}\n\n');
    if (m.note.isNotEmpty) b.write('${m.note}\n\n');
    b.write('---\n\n');
  }
  return b.toString();
}

String _rtf(List<Bookmark> bookmarks, String? title) {
  final b = StringBuffer(r'{\rtf1\ansi\deff0' '\n');
  b.write(r'{\fonttbl{\f0 Helvetica;}{\f1 Courier;}}' '\n');
  b.write(r'{\colortbl;\red255\green0\blue0;\red255\green165\blue0;\red255\green255\blue0;\red0\green255\blue0;'
      r'\red0\green0\blue255;\red128\green0\blue128;\red255\green192\blue203;\red0\green0\blue0;}'
      '\n');
  b.write('\\f0\\fs28\\b ${rtfEscape(title == null ? 'Bookmark Notes' : 'Bookmark Notes: $title')}\\b0\\fs24\\par\n\\par\n');
  for (final m in bookmarks) {
    b.write('\\cf${_rtfColor(m.color)}\\b \\fs26 ${rtfEscape('${bookmarkEmoji(m.color)} ${m.label}')}\\b0\\fs24\\par\n');
    b.write('\\cf8 Time: ${bookmarkTime(m.time)}\\par\n');
    if (m.note.isNotEmpty) b.write('\\par\n${rtfEscape(m.note)}\\par\n');
    b.write('\\par\n');
  }
  b.write('}');
  return b.toString();
}

int _rtfColor(BookmarkColor c) => switch (c) {
      BookmarkColor.red => 1,
      BookmarkColor.orange => 2,
      BookmarkColor.yellow => 3,
      BookmarkColor.green => 4,
      BookmarkColor.blue => 5,
      BookmarkColor.purple => 6,
      BookmarkColor.pink => 7,
      BookmarkColor.defaultColor => 8,
    };

/// Escapes text for RTF: backslash and braces, newlines as paragraphs,
/// and anything outside ASCII as `\uN?` (signed 16-bit UTF-16 units, so
/// emoji become surrogate pairs), which every RTF reader understands.
/// The Swift app wrote non-ASCII bytes as-is, which most readers garble.
String rtfEscape(String text) {
  final b = StringBuffer();
  for (final unit in text.codeUnits) {
    switch (unit) {
      case 0x5C:
        b.write(r'\\');
      case 0x7B:
        b.write(r'\{');
      case 0x7D:
        b.write(r'\}');
      case 0x0A:
        b.write('\\par\n');
      default:
        if (unit < 0x80) {
          b.writeCharCode(unit);
        } else {
          b.write('\\u${unit > 0x7FFF ? unit - 0x10000 : unit}?');
        }
    }
  }
  return b.toString();
}
