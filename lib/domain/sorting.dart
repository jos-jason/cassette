import 'models.dart';

/// Library sort orders. Storage names match the Swift app's
/// `BookSortOption` raw values so the saved preference migrates as-is.
enum BookSortOption {
  titleAZ('title_az', 'Title (A-Z)'),
  authorAZ('author_az', 'Author (A-Z)'),
  recentlyUsed('recently_used', 'Recent'),
  series('series', 'Group by Series');

  const BookSortOption(this.storageName, this.displayName);

  final String storageName;
  final String displayName;

  static BookSortOption fromStorageName(String? name) =>
      values.firstWhere((o) => o.storageName == name, orElse: () => recentlyUsed);
}

/// Case-insensitive comparison, the closest portable match for Swift's
/// `localizedCaseInsensitiveCompare`.
int compareText(String a, String b) {
  final byLower = a.toLowerCase().compareTo(b.toLowerCase());
  return byLower != 0 ? byLower : a.compareTo(b);
}

/// Series order: series name, then numeric book number (numbered books
/// first), then title. Books without a series go last.
int compareBySeries(Book a, Book b) {
  if (a.series != b.series) {
    if (a.series.isEmpty) return 1;
    if (b.series.isEmpty) return -1;
    return compareText(a.series, b.series);
  }
  final n1 = a.bookNumberValue;
  final n2 = b.bookNumberValue;
  if (n1 != null && n2 != null && n1 != n2) return n1.compareTo(n2);
  if (n1 != null && n2 == null) return -1;
  if (n1 == null && n2 != null) return 1;
  return compareText(a.title, b.title);
}

/// Returns a new list of [books] in [option] order.
List<Book> sortBooks(Iterable<Book> books, BookSortOption option) {
  final sorted = books.toList();
  switch (option) {
    case BookSortOption.titleAZ:
      sorted.sort((a, b) => compareText(a.title, b.title));
    case BookSortOption.authorAZ:
      sorted.sort((a, b) => compareText(a.author, b.author));
    case BookSortOption.recentlyUsed:
      sorted.sort((a, b) => b.lastInteracted.compareTo(a.lastInteracted));
    case BookSortOption.series:
      sorted.sort(compareBySeries);
  }
  return sorted;
}
