import 'change.dart';
import 'entities.dart';

/// A change log boiled down to what still matters: for each field of each
/// record, the change that last set it (the one that wins on any device),
/// and nothing older. Records deleted longer ago than [keepDeleted] go
/// altogether, as the database clears them.
///
/// Fields set by one change stay together. The result is in clock order,
/// so applying it gives what applying the whole log gave.
List<Change> compactChanges(Iterable<Change> log, {required DateTime now, Duration keepDeleted = const Duration(days: 90)}) {
  // (entity, id) -> field -> the change that last set it.
  final latest = <String, Map<String, Change>>{};
  for (final c in log) {
    final fields = latest.putIfAbsent('${c.entity}\u0000${c.id}', () => {});
    for (final field in c.fields.keys) {
      final have = fields[field];
      if (have == null || c.hlc > have.hlc) fields[field] = c;
    }
  }
  final cutoff = now.subtract(keepDeleted).millisecondsSinceEpoch;
  final out = <Change>[];
  for (final fields in latest.values) {
    final gone = fields[deletedField];
    if (gone != null && gone.fields[deletedField] == true && gone.hlc.millis < cutoff) {
      // Deleted long ago, and nothing was set after that.
      if (fields.values.every((c) => !(c.hlc > gone.hlc))) continue;
    }
    // Back into changes: the fields of one change that are still the
    // newest stay together.
    final byChange = <Change, Map<String, Object?>>{};
    for (final MapEntry(:key, :value) in fields.entries) {
      byChange.putIfAbsent(value, () => {})[key] = value.fields[key];
    }
    final groups = [for (final MapEntry(:key, :value) in byChange.entries) Change(entity: key.entity, id: key.id, hlc: key.hlc, fields: value)]
      ..sort((a, b) => a.hlc.compareTo(b.hlc));
    // A record is made by the first change that mentions it, so that one
    // carries every field (a later change then sets its own, at its own
    // clock, as before).
    if (groups.length > 1) {
      final everything = {for (final g in groups.reversed) ...g.fields};
      final first = groups.first;
      groups[0] = Change(entity: first.entity, id: first.id, hlc: first.hlc, fields: everything);
    }
    out.addAll(groups);
  }
  out.sort((a, b) {
    final c = a.hlc.compareTo(b.hlc);
    return c != 0 ? c : '${a.entity}${a.id}'.compareTo('${b.entity}${b.id}');
  });
  return out;
}

/// A backend that can shorten the log this device writes.
abstract class CompactsLog {
  /// Replaces this device's log with its compacted form when that is worth
  /// doing. Returns whether it did.
  Future<bool> compactOwnLog({DateTime? now});
}
