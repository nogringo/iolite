import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'storage/local_file.dart';

/// The image [bytes] without what a camera or an editor wrote next to the
/// pixels, the place it was taken first of all. The pixels are not encoded
/// again, and a photo its camera turned still shows upright.
///
/// The same bytes for a format that carries nothing of the sort, and null for
/// an image this cannot clean. A film goes through [cleanFilm].
Uint8List? withoutMetadata(Uint8List bytes, String mimeType) {
  try {
    return switch (mimeType) {
      'image/jpeg' => _cleanJpeg(bytes),
      'image/png' || 'image/apng' => _cleanPng(bytes),
      'image/webp' => _cleanWebp(bytes),
      'image/heic' ||
      'image/heif' ||
      'image/heic-sequence' ||
      'image/heif-sequence' ||
      'image/avif' => _cleanHeif(bytes),
      'image/gif' ||
      'image/bmp' ||
      'image/svg+xml' ||
      'image/x-icon' ||
      'image/vnd.microsoft.icon' => bytes,
      _ =>
        mimeType.startsWith('image/') || mimeType.startsWith('video/')
            ? null
            : bytes,
    };
  } on RangeError {
    return null;
  } on FormatException {
    return null;
  }
}

bool _hasText(Uint8List bytes, int at, String text) {
  if (at < 0 || at + text.length > bytes.length) return false;
  for (var i = 0; i < text.length; i++) {
    if (bytes[at + i] != text.codeUnitAt(i)) return false;
  }
  return true;
}

/// The Exif orientation in the TIFF block at [start], 1 when it says none.
int _orientationIn(Uint8List bytes, int start, int end) {
  final tiff = ByteData.sublistView(bytes, start, end);
  final endian = _hasText(bytes, start, 'II') ? Endian.little : Endian.big;
  try {
    final entries = tiff.getUint32(4, endian);
    final count = tiff.getUint16(entries, endian);
    for (var i = 0; i < count; i++) {
      final entry = entries + 2 + i * 12;
      if (tiff.getUint16(entry, endian) != 0x0112) continue;
      final orientation = tiff.getUint16(entry + 8, endian);
      return orientation >= 1 && orientation <= 8 ? orientation : 1;
    }
  } on RangeError {
    // cut short: it says nothing this could read
  }
  return 1;
}

/// A TIFF block that holds an orientation and nothing else.
Uint8List _orientationTiff(int orientation) => Uint8List.fromList([
  ...ascii.encode('MM'), 0, 42, 0, 0, 0, 8, //
  0, 1, 0x01, 0x12, 0, 3, 0, 0, 0, 1, 0, orientation, 0, 0, //
  0, 0, 0, 0,
]);

Uint8List _cleanJpeg(Uint8List bytes) {
  if (bytes[0] != 0xFF || bytes[1] != 0xD8) throw const FormatException();
  const exif = 'Exif\x00\x00';
  final out = BytesBuilder(copy: false)..add(const [0xFF, 0xD8]);
  final kept = BytesBuilder(copy: false);
  var orientation = 1;
  var at = 2;
  while (at < bytes.length) {
    if (bytes[at] != 0xFF) throw const FormatException();
    final marker = bytes[at + 1];
    if (marker == 0xFF) {
      at++;
      continue;
    }
    // what follows the end is another image, or the film of a live photo
    if (marker == 0xD9) break;
    final length = ByteData.sublistView(bytes).getUint16(at + 2);
    final end = at + 2 + length;
    final body = at + 4;
    final isKept = switch (marker) {
      0xE0 => _hasText(bytes, body, 'JFIF\x00'),
      0xE2 => _hasText(bytes, body, 'ICC_PROFILE\x00'),
      0xEE => _hasText(bytes, body, 'Adobe'),
      >= 0xE1 && <= 0xEF || 0xFE => false,
      _ => true,
    };
    if (marker == 0xE1 && _hasText(bytes, body, exif)) {
      orientation = _orientationIn(bytes, body + exif.length, end);
    }
    if (isKept) kept.add(Uint8List.sublistView(bytes, at, end));
    at = end;
    if (marker != 0xDA) continue;
    // the pixels of a scan, where a marker is an FF that no 00 follows
    while (at + 1 < bytes.length &&
        (bytes[at] != 0xFF ||
            bytes[at + 1] == 0 ||
            bytes[at + 1] >= 0xD0 && bytes[at + 1] <= 0xD7)) {
      at++;
    }
    if (at + 1 >= bytes.length) at = bytes.length;
    kept.add(Uint8List.sublistView(bytes, end, at));
  }
  if (orientation > 1) {
    final tiff = _orientationTiff(orientation);
    out
      ..add([0xFF, 0xE1, 0, 2 + exif.length + tiff.length])
      ..add(ascii.encode(exif))
      ..add(tiff);
  }
  out
    ..add(kept.takeBytes())
    ..add(const [0xFF, 0xD9]);
  return out.takeBytes();
}

Uint8List _cleanPng(Uint8List bytes) {
  const dropped = {'eXIf', 'tEXt', 'zTXt', 'iTXt', 'tIME'};
  if (!_hasText(bytes, 1, 'PNG\r\n')) throw const FormatException();
  final data = ByteData.sublistView(bytes);
  final out = BytesBuilder(copy: false)
    ..add(Uint8List.sublistView(bytes, 0, 8));
  var at = 8;
  while (at < bytes.length) {
    final end = at + 12 + data.getUint32(at);
    final type = latin1.decode(Uint8List.sublistView(bytes, at + 4, at + 8));
    if (!dropped.contains(type)) {
      out.add(Uint8List.sublistView(bytes, at, end));
    }
    at = end;
    if (type == 'IEND') break;
  }
  return out.takeBytes();
}

Uint8List _cleanWebp(Uint8List bytes) {
  if (!_hasText(bytes, 0, 'RIFF') || !_hasText(bytes, 8, 'WEBP')) {
    throw const FormatException();
  }
  const exifFlag = 0x08, xmpFlag = 0x04;
  final data = ByteData.sublistView(bytes);
  final chunks = BytesBuilder();
  int? flagsAt;
  var orientation = 1;
  var at = 12;
  while (at + 8 <= bytes.length) {
    final size = data.getUint32(at + 4, Endian.little);
    final end = at + 8 + size + size % 2;
    if (_hasText(bytes, at, 'EXIF')) {
      // some writers put the header of a JPEG before the block
      final start = at + 8 + (_hasText(bytes, at + 8, 'Exif') ? 6 : 0);
      orientation = _orientationIn(bytes, start, at + 8 + size);
    } else if (!_hasText(bytes, at, 'XMP ')) {
      if (_hasText(bytes, at, 'VP8X')) flagsAt = chunks.length + 8;
      chunks.add(Uint8List.sublistView(bytes, at, end.clamp(0, bytes.length)));
    }
    at = end;
  }
  final turned = orientation > 1 && flagsAt != null;
  if (turned) {
    final tiff = _orientationTiff(orientation);
    chunks
      ..add(ascii.encode('EXIF'))
      ..add(_uint32(tiff.length, Endian.little))
      ..add(tiff);
  }
  final body = chunks.takeBytes();
  if (flagsAt != null) {
    body[flagsAt] &= ~(xmpFlag | (turned ? 0 : exifFlag));
  }
  return (BytesBuilder(copy: false)
        ..add(ascii.encode('RIFF'))
        ..add(_uint32(body.length + 4, Endian.little))
        ..add(ascii.encode('WEBP'))
        ..add(body))
      .takeBytes();
}

Uint8List _uint32(int value, Endian endian) =>
    Uint8List.sublistView(ByteData(4)..setUint32(0, value, endian));

/// A box of an ISO media file: where it starts, where its content does, and
/// where it ends.
typedef _Box = ({String type, int start, int body, int end});

List<_Box> _boxesIn(Uint8List bytes, int start, int end) => _boxes(
  (at) => Uint8List.sublistView(bytes, at, min(at + 16, bytes.length)),
  start,
  end,
);

List<_Box> _boxesOf(FileBytes film, int start, int end) =>
    _boxes((at) => film.read(at, 16), start, end);

/// [headAt] gives the 16 bytes from a place on, or fewer at the end.
List<_Box> _boxes(Uint8List Function(int at) headAt, int start, int end) {
  final boxes = <_Box>[];
  var at = start;
  while (at + 8 <= end) {
    final head = headAt(at);
    final data = ByteData.sublistView(head);
    var size = data.getUint32(0);
    var body = at + 8;
    if (size == 1) {
      if (head.length < 16) throw const FormatException();
      // dart2js has no 64-bit integers
      size = data.getUint32(8) * 0x100000000 + data.getUint32(12);
      body += 8;
    } else if (size == 0) {
      size = end - at;
    }
    if (size < body - at || at + size > end) throw const FormatException();
    final type = latin1.decode(Uint8List.sublistView(head, 4, 8));
    boxes.add((type: type, start: at, body: body, end: at + size));
    at += size;
  }
  return boxes;
}

const _filmTypes = {
  'video/mp4',
  'video/quicktime',
  'video/x-m4v',
  'video/3gpp',
  'video/3gpp2',
};

/// The handlers of the tracks that are neither seen, heard nor read: what an
/// action camera or a phone measured all along, its position first of all.
const _measures = {'meta', 'camm', 'data', 'fdsc', 'nrtm', 'priv', 'psmd'};

/// Empties, in [film] itself, the boxes and the tracks that say where and with
/// what it was shot. They stay as free space of the same size, since a film
/// names its frames by their place in the file. False, and [film] as it was,
/// when this cannot clean it.
Future<bool> cleanFilm(LocalFile film, String mimeType) async =>
    _filmTypes.contains(mimeType) && await film.edit(_cleanMovie);

bool _cleanMovie(FileBytes film) {
  final emptied = <_Box>[];
  final wiped = <_Range>[];
  void look(List<_Box> boxes) {
    for (final box in boxes) {
      switch (box.type) {
        case 'trak' when _measures.contains(_handlerOf(film, box)):
          wiped.addAll(_samplesOf(film, box));
          emptied.add(box);
        case 'moov' || 'trak' || 'moof' || 'traf':
          look(_boxesOf(film, box.body, box.end));
        case 'udta' || 'meta' || 'uuid':
          emptied.add(box);
      }
    }
  }

  try {
    final boxes = _boxesOf(film, 0, film.length);
    if (!boxes.any((box) => box.type == 'moov')) return false;
    look(boxes);
    final media = boxes.where((box) => box.type == 'mdat');
    bool isMedia(_Range range) =>
        media.any((box) => range.start >= box.body && range.end <= box.end);
    if (!wiped.every(isMedia)) return false;
    // the pieces of a film in fragments say themselves where their samples are
    final hasMeasures = emptied.any((box) => box.type == 'trak');
    if (hasMeasures && boxes.any((box) => box.type == 'moof')) return false;
  } on FormatException {
    return false;
  } on RangeError {
    return false;
  }
  final zeros = Uint8List(64 * 1024);
  void wipe(int start, int end) {
    for (var at = start; at < end; at += zeros.length) {
      film.write(
        at,
        Uint8List.sublistView(zeros, 0, min(zeros.length, end - at)),
      );
    }
  }

  for (final box in emptied) {
    film.write(box.start + 4, ascii.encode('free'));
    wipe(box.body, box.end);
  }
  for (final (:start, :end) in wiped) {
    wipe(start, end);
  }
  return true;
}

typedef _Range = ({int start, int end});

/// The box down the [path] in [box], null without one.
_Box? _boxAt(FileBytes film, _Box box, List<String> path) {
  _Box? found = box;
  for (final type in path) {
    if (found == null) return null;
    found = _boxesOf(
      film,
      found.body,
      found.end,
    ).where((box) => box.type == type).firstOrNull;
  }
  return found;
}

String? _handlerOf(FileBytes film, _Box track) =>
    switch (_boxAt(film, track, const ['mdia', 'hdlr'])) {
      final handler? => latin1.decode(film.read(handler.body + 8, 4)),
      null => null,
    };

/// Where the samples of [track] are in [film], a chunk at a time.
List<_Range> _samplesOf(FileBytes film, _Box track) {
  final table = _boxAt(film, track, const ['mdia', 'minf', 'stbl']);
  if (table == null) throw const FormatException();
  final boxes = {
    for (final box in _boxesOf(film, table.body, table.end)) box.type: box,
  };
  ByteData read(_Box? box) => box == null
      ? throw const FormatException()
      : ByteData.sublistView(film.read(box.body, box.end - box.body));

  final sizes = read(boxes['stsz']), runs = read(boxes['stsc']);
  final isWide = boxes['stco'] == null;
  final places = read(boxes[isWide ? 'co64' : 'stco']);
  // each has a version and flags first
  final sizeOfAll = sizes.getUint32(4), samples = sizes.getUint32(8);
  int sizeOf(int sample) =>
      sizeOfAll > 0 ? sizeOfAll : sizes.getUint32(12 + sample * 4);

  final ranges = <_Range>[];
  final runCount = runs.getUint32(4), chunks = places.getUint32(4);
  var sample = 0, run = -1, perChunk = 0;
  for (var chunk = 0; chunk < chunks && sample < samples; chunk++) {
    // a run goes on until the first chunk of the next one, counted from 1
    while (run + 1 < runCount &&
        runs.getUint32(8 + (run + 1) * 12) <= chunk + 1) {
      run++;
      perChunk = runs.getUint32(8 + run * 12 + 4);
    }
    final start = isWide
        ? places.getUint32(8 + chunk * 8) * 0x100000000 +
              places.getUint32(12 + chunk * 8)
        : places.getUint32(8 + chunk * 4);
    var end = start;
    for (var i = 0; i < perChunk && sample < samples; i++) {
      end += sizeOf(sample++);
    }
    ranges.add((start: start, end: end));
  }
  if (sample < samples) throw const FormatException();
  return ranges;
}

/// Empties the Exif and XMP items of a HEIF image where they are. Its
/// orientation is a property of the image, apart from them.
Uint8List _cleanHeif(Uint8List bytes) {
  final out = Uint8List.fromList(bytes);
  final data = ByteData.sublistView(out);
  final meta = _boxesIn(
    out,
    0,
    out.length,
  ).where((box) => box.type == 'meta').firstOrNull;
  if (meta == null) throw const FormatException();
  // a version and flags come first
  final boxes = {
    for (final box in _boxesIn(out, meta.body + 4, meta.end)) box.type: box,
  };
  final (items, places) = (boxes['iinf'], boxes['iloc']);
  if (items == null || places == null) throw const FormatException();

  final named = <int, String>{};
  final countSize = out[items.body] == 0 ? 2 : 4;
  for (final item in _boxesIn(out, items.body + 4 + countSize, items.end)) {
    final version = out[item.body];
    if (item.type != 'infe' || version < 2) throw const FormatException();
    final idAt = item.body + 4;
    final id = version == 2 ? data.getUint16(idAt) : data.getUint32(idAt);
    final typeAt = idAt + (version == 2 ? 2 : 4) + 2;
    for (final type in const ['Exif', 'mime']) {
      if (_hasText(out, typeAt, type)) named[id] = type;
    }
  }
  if (named.isEmpty) return out;

  final version = out[places.body];
  var at = places.body + 4;
  int read(int size) {
    final value = switch (size) {
      0 => 0,
      2 => data.getUint16(at),
      4 => data.getUint32(at),
      8 => data.getUint32(at) * 0x100000000 + data.getUint32(at + 4),
      _ => throw const FormatException(),
    };
    at += size;
    return value;
  }

  final sizes = read(2);
  final offsetSize = sizes >> 12, lengthSize = sizes >> 8 & 15;
  final baseSize = sizes >> 4 & 15;
  final indexSize = version == 0 ? 0 : sizes & 15;
  final count = read(version < 2 ? 2 : 4);
  for (var i = 0; i < count; i++) {
    final id = read(version < 2 ? 2 : 4);
    final method = version == 0 ? 0 : read(2) & 15;
    read(2);
    final base = read(baseSize);
    final extents = read(2);
    final type = named.remove(id);
    for (var j = 0; j < extents; j++) {
      read(indexSize);
      final offset = read(offsetSize);
      final length = read(lengthSize);
      if (type == null) continue;
      final from = switch (method) {
        0 => base + offset,
        1 when boxes['idat'] != null => boxes['idat']!.body + base + offset,
        _ => throw const FormatException(),
      };
      // no length is the rest of the file, pixels included
      if (length == 0) throw const FormatException();
      out.fillRange(from, from + length, 0);
      // one that still reads as Exif, with no entry: zeros end it
      const empty = [0, 0, 0, 0, 0x4D, 0x4D, 0, 42, 0, 0, 0, 8];
      if (type == 'Exif' && j == 0 && length >= empty.length + 6) {
        out.setAll(from, empty);
      }
    }
  }
  if (named.isNotEmpty) throw const FormatException();
  return out;
}
