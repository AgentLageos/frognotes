import 'dart:convert';
import 'dart:typed_data';

/// Thrown when bytes are not valid protobuf wire format.
class ProtobufFormatException implements Exception {
  ProtobufFormatException(this.message);

  final String message;

  @override
  String toString() => 'ProtobufFormatException: $message';
}

/// A fixed32 or fixed64 value: its raw little-endian bytes (4 or 8).
class ProtoFixed {
  const ProtoFixed(this.bytes);

  final Uint8List bytes;

  ByteData get _data => ByteData.sublistView(bytes);

  double get asFloat32 => _data.getFloat32(0, Endian.little);

  double get asFloat64 => _data.getFloat64(0, Endian.little);
}

/// A protobuf message decoded without a schema: every field number with its values, in the
/// order they appear. For reverse-engineered formats, where fields are only known by number.
///
/// Values are kept by wire type: varints as [int] (64 bit; unsigned values above 2^63 wrap to
/// negative), fixed32 / fixed64 as [ProtoFixed], length-delimited fields as [Uint8List] views
/// into the decoded data (read them with [bytes], [string] or [message]).
class ProtoMessage {
  ProtoMessage._(this._fields);

  final Map<int, List<Object>> _fields;

  /// Decodes [data]. Throws a [ProtobufFormatException] for truncated data and for groups
  /// (wire types 3 and 4, unused by the formats read here).
  factory ProtoMessage.decode(Uint8List data) {
    final fields = <int, List<Object>>{};
    final reader = _Reader(data);
    while (!reader.atEnd) {
      final key = reader.varint();
      final field = key >> 3;
      if (field <= 0) throw ProtobufFormatException('invalid field number $field');
      final Object value = switch (key & 7) {
        0 => reader.varint(),
        1 => ProtoFixed(reader.take(8)),
        2 => reader.take(reader.varint()),
        5 => ProtoFixed(reader.take(4)),
        final type => throw ProtobufFormatException('unsupported wire type $type in field $field'),
      };
      (fields[field] ??= []).add(value);
    }
    return ProtoMessage._(fields);
  }

  /// Decodes [data], or returns null if it is not a valid message.
  static ProtoMessage? tryDecode(Uint8List data) {
    try {
      return ProtoMessage.decode(data);
    } on ProtobufFormatException {
      return null;
    }
  }

  /// The field numbers present, in the order they first appear.
  Iterable<int> get fieldNumbers => _fields.keys;

  bool has(int field) => _fields.containsKey(field);

  /// All values of [field] (repeated fields), raw.
  List<Object> all(int field) => _fields[field] ?? const [];

  /// The last value of [field] (protobuf: the last one wins), raw.
  Object? raw(int field) => _fields[field]?.last;

  /// [field] as a varint; null if missing or of another wire type.
  int? integer(int field) => switch (raw(field)) { final int v => v, _ => null };

  /// [field] as a float (fixed32); null if missing or of another wire type.
  double? float32(int field) => switch (raw(field)) {
        final ProtoFixed f when f.bytes.length == 4 => f.asFloat32,
        _ => null,
      };

  /// [field] as a double (fixed64); null if missing or of another wire type.
  double? float64(int field) => switch (raw(field)) {
        final ProtoFixed f when f.bytes.length == 8 => f.asFloat64,
        _ => null,
      };

  /// [field] as length-delimited bytes; null if missing or of another wire type.
  Uint8List? bytes(int field) => switch (raw(field)) { final Uint8List b => b, _ => null };

  /// [field] as a UTF-8 string; null if missing, not length-delimited or not valid UTF-8.
  String? string(int field) {
    final b = bytes(field);
    if (b == null) return null;
    try {
      return utf8.decode(b);
    } on FormatException {
      return null;
    }
  }

  /// [field] as a nested message; null if missing, not length-delimited or not a valid message.
  ProtoMessage? message(int field) {
    final b = bytes(field);
    return b == null ? null : tryDecode(b);
  }

  /// All values of [field] that decode as nested messages (repeated message fields).
  List<ProtoMessage> messages(int field) => [
        for (final value in all(field))
          if (value is Uint8List) ?tryDecode(value),
      ];
}

class _Reader {
  _Reader(this.data);

  final Uint8List data;
  int offset = 0;

  bool get atEnd => offset >= data.length;

  int varint() {
    var result = 0;
    var shift = 0;
    while (true) {
      if (offset >= data.length) throw ProtobufFormatException('truncated varint');
      final byte = data[offset++];
      if (shift < 64) result |= (byte & 0x7f) << shift;
      if (byte < 0x80) return result;
      shift += 7;
      if (shift >= 70) throw ProtobufFormatException('varint too long');
    }
  }

  Uint8List take(int length) {
    if (length < 0 || offset + length > data.length) throw ProtobufFormatException('truncated field');
    final view = Uint8List.sublistView(data, offset, offset + length);
    offset += length;
    return view;
  }
}

/// Splits [data] into length-delimited records (a varint length, then that many bytes,
/// repeated): the framing of log-style files holding one protobuf message per record.
/// Throws a [ProtobufFormatException] if the last record is truncated.
List<Uint8List> lengthDelimitedRecords(Uint8List data) {
  final reader = _Reader(data);
  final records = <Uint8List>[];
  while (!reader.atEnd) {
    records.add(reader.take(reader.varint()));
  }
  return records;
}
