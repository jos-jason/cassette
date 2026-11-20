import 'dart:convert';

import 'change.dart';

/// Where changes go between devices: PocketBase (Phase 8) or a cloud
/// folder (Phase 9). Files (audio and art) come in a later slice.
abstract class SyncBackend {
  /// A name for this backend and account, so each keeps its own place
  /// in [pull].
  String get id;

  /// Stores [changes], in order. Throws when it can't; nothing is lost,
  /// since they stay in the change log until this succeeds.
  Future<void> push(List<Change> changes);

  /// Changes stored after [cursor] (null: from the start), at most
  /// [limit], with the cursor to carry on from.
  Future<PullPage> pull(String? cursor, {int limit = 500});
}

class PullPage {
  const PullPage(this.changes, this.cursor, {required this.more});
  final List<Change> changes;
  final String? cursor;
  final bool more;
}

/// A backend in memory: changes in the order they were pushed. For tests
/// with several devices in one process, and for the engine's own tests.
class MemorySyncBackend implements SyncBackend {
  MemorySyncBackend({this.id = 'memory'});

  @override
  final String id;

  final changes = <Change>[];

  /// When set, every call fails with it (offline).
  Object? failWith;

  @override
  Future<void> push(List<Change> batch) async {
    if (failWith case final e?) throw e;
    // Through JSON, as over a network.
    changes.addAll([for (final c in batch) Change.fromJson(_roundTrip(c.toJson()))]);
  }

  @override
  Future<PullPage> pull(String? cursor, {int limit = 500}) async {
    if (failWith case final e?) throw e;
    final from = cursor == null ? 0 : int.parse(cursor);
    final to = (from + limit).clamp(0, changes.length);
    return PullPage([for (final c in changes.sublist(from, to)) Change.fromJson(_roundTrip(c.toJson()))], '$to', more: to < changes.length);
  }

  static Map<String, Object?> _roundTrip(Map<String, Object?> j) => Map<String, Object?>.from(jsonDecode(jsonEncode(j)) as Map);
}
