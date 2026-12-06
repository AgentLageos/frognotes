import 'dart:typed_data';

/// Thrown for invalid LZ4 data.
class Lz4FormatException implements Exception {
  Lz4FormatException(this.message);

  final String message;

  @override
  String toString() => 'Lz4FormatException: $message';
}

/// Decompresses one raw LZ4 block (no frame header, no checksum) of [decompressedSize] bytes.
Uint8List lz4DecompressBlock(Uint8List src, int decompressedSize) {
  final dst = Uint8List(decompressedSize);
  var s = 0;
  var d = 0;

  int extendedLength(int length) {
    if (length != 15) return length;
    while (true) {
      if (s >= src.length) throw Lz4FormatException('truncated length');
      final byte = src[s++];
      length += byte;
      if (byte != 255) return length;
    }
  }

  while (s < src.length) {
    final token = src[s++];
    final literals = extendedLength(token >> 4);
    if (s + literals > src.length || d + literals > dst.length) throw Lz4FormatException('literals out of range');
    dst.setRange(d, d + literals, src, s);
    s += literals;
    d += literals;
    if (s >= src.length) break; // the last sequence has literals only

    if (s + 2 > src.length) throw Lz4FormatException('truncated match offset');
    final offset = src[s] | src[s + 1] << 8;
    s += 2;
    if (offset == 0 || offset > d) throw Lz4FormatException('invalid match offset $offset');
    final length = extendedLength(token & 15) + 4;
    if (d + length > dst.length) throw Lz4FormatException('match out of range');
    // Byte by byte: a match may overlap the bytes it produces.
    for (var i = 0; i < length; i++, d++) {
      dst[d] = dst[d - offset];
    }
  }
  if (d != decompressedSize) throw Lz4FormatException('decompressed $d bytes, expected $decompressedSize');
  return dst;
}

/// Whether [data] starts like an Apple LZ4 stream ([appleLz4Decompress]).
bool isAppleLz4(Uint8List data) =>
    data.length >= 4 && data[0] == 0x62 && data[1] == 0x76 && data[2] == 0x34 && (data[3] == 0x31 || data[3] == 0x2d);

/// Decompresses Apple's LZ4 framing (`COMPRESSION_LZ4` of Apple's Compression framework): blocks
/// of `bv41` + u32 decompressed size + u32 compressed size + raw LZ4 block, or `bv4-` + u32 size
/// + stored bytes, ended by `bv4$` (or the end of the data).
Uint8List appleLz4Decompress(Uint8List data) {
  final out = BytesBuilder(copy: false);
  final view = ByteData.sublistView(data);
  var i = 0;
  while (i + 4 <= data.length) {
    if (data[i] != 0x62 || data[i + 1] != 0x76 || data[i + 2] != 0x34) {
      throw Lz4FormatException('unknown block magic at $i');
    }
    switch (data[i + 3]) {
      case 0x31: // bv41: compressed block
        if (i + 12 > data.length) throw Lz4FormatException('truncated block header');
        final size = view.getUint32(i + 4, Endian.little);
        final compressed = view.getUint32(i + 8, Endian.little);
        i += 12;
        if (i + compressed > data.length) throw Lz4FormatException('truncated block');
        out.add(lz4DecompressBlock(Uint8List.sublistView(data, i, i + compressed), size));
        i += compressed;
      case 0x2d: // bv4-: stored block
        if (i + 8 > data.length) throw Lz4FormatException('truncated block header');
        final size = view.getUint32(i + 4, Endian.little);
        i += 8;
        if (i + size > data.length) throw Lz4FormatException('truncated block');
        out.add(Uint8List.sublistView(data, i, i + size));
        i += size;
      case 0x24: // bv4$: end of stream
        return out.takeBytes();
      default:
        throw Lz4FormatException('unknown block magic at $i');
    }
  }
  return out.takeBytes();
}
