import 'dart:convert';

import '../../domain/models.dart';
import 'abs_models.dart';

/// A server book's details are the server's until they're changed here
/// (D9): each field shown is compared with the server's value as last
/// seen ([Book.serverDetails]). Fields not changed here follow the
/// server when it changes them; changed ones stay, until "Reset to the
/// server's". Pure functions, tested without a server.

/// The details Cassette shows, and which can be changed here.
enum ServerField { title, subtitle, author, series, bookNumber, genre }

extension on Book {
  String field(ServerField f) => switch (f) {
        ServerField.title => title,
        ServerField.subtitle => subtitle,
        ServerField.author => author,
        ServerField.series => series,
        ServerField.bookNumber => bookNumber,
        ServerField.genre => genre,
      };
}

/// The server's values for a book, as stored in [Book.serverDetails].
Map<ServerField, String> detailsFromServer(AbsBook b) => {
      ServerField.title: b.title,
      ServerField.subtitle: b.subtitle,
      ServerField.author: b.author,
      ServerField.series: b.series,
      ServerField.bookNumber: b.seriesNumber,
      ServerField.genre: b.genres.firstOrNull ?? '',
    };

String encodeServerDetails(Map<ServerField, String> d) => jsonEncode({for (final MapEntry(:key, :value) in d.entries) key.name: value});

/// The stored server values, or null for a book that has none (one added
/// before they were kept).
Map<ServerField, String>? decodeServerDetails(String? json) {
  if (json == null) return null;
  try {
    final j = jsonDecode(json);
    if (j is! Map) return null;
    return {
      for (final f in ServerField.values)
        if (j[f.name] is String) f: j[f.name] as String,
    };
  } on FormatException {
    return null;
  }
}

/// The fields of [book] changed here.
Set<ServerField> editedFields(Book book) {
  final server = decodeServerDetails(book.serverDetails);
  if (server == null) return const {};
  return {
    for (final f in ServerField.values)
      if (server.containsKey(f) && server[f] != book.field(f)) f,
  };
}

Book _withField(Book b, ServerField f, String v) => switch (f) {
      ServerField.title => b.copyWith(title: v),
      ServerField.subtitle => b.copyWith(subtitle: v),
      ServerField.author => b.copyWith(author: v),
      ServerField.series => b.copyWith(series: v),
      ServerField.bookNumber => b.copyWith(bookNumber: v),
      ServerField.genre => b.copyWith(genre: v),
    };

/// [book] updated with what the server says now: the fields not changed
/// here take the server's new values; the changed ones stay. The length
/// follows the server too. A book with no stored server values takes
/// them all as they are now, without changing what's shown.
Book followServer(Book book, AbsBook latest) {
  final before = decodeServerDetails(book.serverDetails);
  final now = detailsFromServer(latest);
  var out = book;
  if (before != null) {
    for (final f in ServerField.values) {
      if (before[f] == book.field(f) && now[f] != book.field(f)) out = _withField(out, f, now[f]!);
    }
  }
  if (latest.duration > Duration.zero && book.audioStatus != AudioStatus.local) out = out.copyWith(duration: latest.duration);
  return out.copyWith(serverDetails: () => encodeServerDetails(now));
}

/// [book] with every field back to the server's (as last seen).
Book resetToServer(Book book) {
  final server = decodeServerDetails(book.serverDetails);
  if (server == null) return book;
  var out = book;
  for (final MapEntry(:key, :value) in server.entries) {
    out = _withField(out, key, value);
  }
  return out;
}
