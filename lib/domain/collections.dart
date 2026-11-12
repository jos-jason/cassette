import 'models.dart';
import 'sorting.dart';

/// Builds the automatic series and author collections from the library.
///
/// Same rules as the Swift app's `syncAutoGroups`: a collection exists for
/// every series (or author) shared by at least two books. Series collections
/// are ordered by book number, author collections by title.
///
/// Unlike the Swift app these are computed on demand rather than stored, so
/// there is nothing to keep in step, clean up, or sync.
List<BookGroup> autoCollections(Iterable<Book> books) {
  return [
    ..._autoGroups(books, AutoGroupType.series, (b) => b.series, compareBySeries),
    ..._autoGroups(books, AutoGroupType.author, (b) => b.author,
        (a, b) => compareText(a.title, b.title)),
  ];
}

List<BookGroup> _autoGroups(
  Iterable<Book> books,
  AutoGroupType type,
  String Function(Book) tag,
  int Function(Book, Book) order,
) {
  final byTag = <String, List<Book>>{};
  for (final book in books) {
    final key = tag(book).trim();
    if (key.isEmpty) continue;
    byTag.putIfAbsent(key, () => []).add(book);
  }
  final names = byTag.keys.where((k) => byTag[k]!.length >= 2).toList()..sort(compareText);
  return [
    for (final name in names)
      BookGroup(
        // Deterministic ID so the UI can keep selection/scroll state.
        id: 'auto-${type.name}-$name',
        name: name,
        bookIds: (byTag[name]!..sort(order)).map((b) => b.id).toList(),
        autoGroupType: type,
      ),
  ];
}
