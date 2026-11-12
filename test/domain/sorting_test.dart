import 'package:cassette/domain/collections.dart';
import 'package:cassette/domain/models.dart';
import 'package:cassette/domain/sorting.dart';
import 'package:flutter_test/flutter_test.dart';

Book book(String title,
    {String author = '', String series = '', String number = '', int daysAgo = 0}) {
  final t = DateTime(2026, 1, 1).subtract(Duration(days: daysAgo));
  return Book(
    id: title,
    title: title,
    author: author,
    series: series,
    bookNumber: number,
    dateAdded: t,
    lastInteracted: t,
  );
}

List<String> titles(List<Book> books) => books.map((b) => b.title).toList();

void main() {
  group('sortBooks', () {
    test('title A-Z ignores case', () {
      final sorted = sortBooks([book('banana'), book('Apple'), book('cherry')], BookSortOption.titleAZ);
      expect(titles(sorted), ['Apple', 'banana', 'cherry']);
    });

    test('recent puts the latest interaction first', () {
      final sorted = sortBooks(
          [book('old', daysAgo: 9), book('new', daysAgo: 0), book('mid', daysAgo: 3)],
          BookSortOption.recentlyUsed);
      expect(titles(sorted), ['new', 'mid', 'old']);
    });

    test('series: numeric book order, unnumbered after numbered, no series last', () {
      final sorted = sortBooks([
        book('Loose'),
        book('Third', series: 'Expanse', number: '10'),
        book('Novella', series: 'Expanse', number: '2.5'),
        book('Extra', series: 'Expanse'),
        book('First', series: 'Expanse', number: '1'),
        book('Hobbit', series: 'Arda', number: '1'),
      ], BookSortOption.series);
      expect(titles(sorted), ['Hobbit', 'First', 'Novella', 'Third', 'Extra', 'Loose']);
    });

    test('storage names match the Swift app', () {
      expect(BookSortOption.fromStorageName('author_az'), BookSortOption.authorAZ);
      expect(BookSortOption.fromStorageName('nonsense'), BookSortOption.recentlyUsed);
    });
  });

  group('autoCollections', () {
    test('needs at least two books per series or author', () {
      final groups = autoCollections([
        book('A', author: 'Le Guin', series: 'Earthsea', number: '2'),
        book('B', author: 'Le Guin', series: 'Earthsea', number: '1'),
        book('C', author: 'Solo Author', series: 'Solo Series'),
      ]);
      expect(groups.map((g) => g.name), ['Earthsea', 'Le Guin']);
      expect(groups.first.autoGroupType, AutoGroupType.series);
      expect(groups.first.bookIds, ['B', 'A'], reason: 'series ordered by book number');
    });

    test('trims tag whitespace', () {
      final groups = autoCollections([book('A', author: 'Herbert '), book('B', author: 'Herbert')]);
      expect(groups.single.name, 'Herbert');
    });
  });

  test('bookmark colors round-trip, unknown names fall back to default', () {
    for (final c in BookmarkColor.values) {
      expect(BookmarkColor.fromStorageName(c.storageName), c);
    }
    expect(BookmarkColor.fromStorageName('teal'), BookmarkColor.defaultColor);
  });
}
