import 'hlc.dart';

/// One change to one record, as it travels between devices: the fields
/// it set, all at the same clock.
class Change {
  const Change({required this.entity, required this.id, required this.hlc, required this.fields});

  /// A [SyncEntity] name.
  final String entity;
  final String id;
  final Hlc hlc;

  /// Field name to value, as SQLite stores it; `deleted` is a bool.
  final Map<String, Object?> fields;

  /// The device that made it.
  String get device => hlc.nodeId;

  Map<String, Object?> toJson() => {'entity': entity, 'id': id, 'hlc': hlc.toString(), 'fields': fields};

  factory Change.fromJson(Map<String, Object?> j) => Change(
        entity: j['entity'] as String,
        id: j['id'] as String,
        hlc: Hlc.parse(j['hlc'] as String),
        fields: Map<String, Object?>.from(j['fields'] as Map),
      );

  @override
  String toString() => 'Change($entity $id @$hlc $fields)';
}
