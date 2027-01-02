/// How the text of a message reads: its web addresses, and the little
/// markdown chats use. Other NIP-17 apps show the marks as they were typed,
/// so only what reads well either way is drawn.
library;

import '../mentions.dart';

typedef TextLink = ({int start, int end, Uri uri});

/// Where a domain written alone ends, among those that seldom end the name
/// of a file too.
const _bareDomainEndings =
    'com|org|net|edu|gov|info|io|co|me|ly|dev|xyz|pub|social|blog|news|chat|'
    'eu|fr|be|ch|ca|de|es|it|nl|uk|us';

final _candidates = RegExp(
  r'\b(?:https?://|www\.)[^\s<>"]+'
  // a domain alone, but not the end of an email address
  r'|(?<![\w@.-])(?:[a-z0-9](?:[a-z0-9-]*[a-z0-9])?\.)+'
  '(?:$_bareDomainEndings)'
  r'(?![\w@-]|\.\w)(?:[/?#][^\s<>"]*)?',
  caseSensitive: false,
);
final _scheme = RegExp('^https?://', caseSensitive: false);
const _closing = {')': '(', ']': '[', '}': '{', '»': '«'};
final _punctuation = RegExp(r"""[.,;:!?'*_~`\u201D\u2019\u2026]$""");

/// The web addresses in [text], without the punctuation of the sentence
/// around them.
List<TextLink> linksIn(String text) => [
  for (final match in _candidates.allMatches(text))
    ?_linkAt(match.start, match[0]!),
];

TextLink? _linkAt(int start, String candidate) {
  var link = candidate;
  while (link.isNotEmpty) {
    final last = link[link.length - 1];
    final opening = _closing[last];
    final isAround = opening == null
        ? _punctuation.hasMatch(link)
        // one that the address opened belongs to it
        : last.allMatches(link).length > opening.allMatches(link).length;
    if (!isAround) break;
    link = link.substring(0, link.length - 1);
  }
  final hasScheme = _scheme.hasMatch(link);
  final uri = Uri.tryParse(hasScheme ? link : 'https://$link');
  if (uri == null || uri.host.isEmpty) return null;
  // www. alone, or a word that starts like it
  if (link.toLowerCase().startsWith('www.') &&
      uri.host.split('.').where((p) => p.isNotEmpty).length < 3) {
    return null;
  }
  return (start: start, end: start + link.length, uri: uri);
}

/// A piece of a message with one look.
class MarkdownPiece {
  final String text;
  final bool bold, italic, code;

  /// The page a tap opens, or the `nostr:` address of [person]. Null for text.
  final Uri? link;

  /// The pubkey of who [text] is the address of: their name shows instead.
  final String? person;

  const MarkdownPiece(
    this.text, {
    this.bold = false,
    this.italic = false,
    this.code = false,
    this.link,
    this.person,
  });

  bool get isPlain => !bold && !italic && !code && link == null;
}

/// [text] as it shows, without its marks: `**bold**`, `*italics*` or
/// `_italics_`, `` `code` ``, blocks of code between two lines of ```, and
/// items of a list, which start with `-`, `*` or `+`. A mark stays when a
/// letter or a figure touches it on the outside, as in `snake_case` or
/// `2*3*4`. A link `[text](address)` shows its address, after its text when
/// they differ: the text alone would hide where it leads.
List<MarkdownPiece> markdownOf(String text) {
  final pieces = _Pieces();
  final lines = text.split('\n');
  for (var at = 0; at < lines.length; at++) {
    if (at > 0) pieces.add('\n');
    final line = lines[at];
    if (_fence.firstMatch(line)?[1] case final fence?) {
      final end = lines.indexWhere(
        (line) =>
            (_closingFence.firstMatch(line)?[1]?.length ?? 0) >= fence.length,
        at + 1,
      );
      if (end > 0) {
        pieces.add(lines.sublist(at + 1, end).join('\n'), code: true);
        at = end;
        continue;
      }
    }
    _readLine(line, pieces);
  }
  return pieces.done();
}

/// [text] on screen, as one string, where [nameOf] names people, and
/// [fileOf] the files that addresses lead to, null for an address that stays.
String plainTextOf(
  String text,
  String Function(String pubkey) nameOf, {
  String? Function(Uri link)? fileOf,
}) => [
  for (final MarkdownPiece(:text, :person, :link) in markdownOf(text))
    if (person != null)
      nameOf(person)
    else if (link != null)
      fileOf?.call(link) ?? text
    else
      text,
].join();

final _fence = RegExp(r'^ {0,3}(`{3,})[^`]*$');
final _closingFence = RegExp(r'^ {0,3}(`{3,})\s*$');
final _bullet = RegExp(r'^(\s*)[-*+](\s+)(?=\S)');
final _ticks = RegExp('`+');
final _markdownLink = RegExp(
  r'\[([^\[\]\n]+)\]\((https?://(?:[^\s()]|\([^\s()]*\))+)\)',
  caseSensitive: false,
);
final _letterOrFigure = RegExp(r'[\p{L}\p{N}]', unicode: true);
final _trailingSlashes = RegExp(r'/+$');

void _readLine(String line, _Pieces pieces) {
  if (_bullet.firstMatch(line) case final bullet?) {
    pieces.add('${bullet[1]}•${bullet[2]}');
    line = line.substring(bullet.end);
  }
  final atoms = _atomsIn(line);
  final atomAt = List<_Atom?>.filled(line.length, null);
  for (final atom in atoms) {
    atomAt.fillRange(atom.start, atom.end, atom);
  }
  final bold = List.filled(line.length, false);
  final italic = List.filled(line.length, false);
  final hidden = List.filled(line.length, false);
  for (final (open, close) in _emphasesIn(line, atomAt)) {
    hidden
      ..fillRange(open.start, open.end, true)
      ..fillRange(close.start, close.end, true);
    final length = open.end - open.start;
    if (length > 1) bold.fillRange(open.end, close.start, true);
    if (length != 2) italic.fillRange(open.end, close.start, true);
  }
  var at = 0;
  while (at < line.length) {
    if (atomAt[at] case final atom?) {
      atom.show(pieces, bold[at], italic[at]);
      at = atom.end;
    } else {
      if (!hidden[at]) pieces.add(line[at], bold: bold[at], italic: italic[at]);
      at++;
    }
  }
}

/// What no mark goes into, in order: code, links, then people.
List<_Atom> _atomsIn(String line) {
  final atoms = <_Atom>[];
  bool isFree(int start, int end) =>
      atoms.every((atom) => end <= atom.start || start >= atom.end);
  final runs = _ticks.allMatches(line).toList();
  for (var at = 0; at < runs.length; at++) {
    final open = runs[at];
    final length = open.end - open.start;
    final closing = runs.indexWhere(
      (run) => run.end - run.start == length,
      at + 1,
    );
    if (closing < 0) continue;
    final close = runs[closing];
    var code = line.substring(open.end, close.start);
    if (code.length > 2 &&
        code.startsWith(' ') &&
        code.endsWith(' ') &&
        code.trim().isNotEmpty) {
      code = code.substring(1, code.length - 1);
    }
    atoms.add(
      _Atom(
        open.start,
        close.end,
        (pieces, bold, italic) =>
            pieces.add(code, bold: bold, italic: italic, code: true),
      ),
    );
    at = closing;
  }
  for (final match in _markdownLink.allMatches(line)) {
    final uri = Uri.tryParse(match[2]!);
    if (uri == null || uri.host.isEmpty || !isFree(match.start, match.end)) {
      continue;
    }
    final text = match[1]!.trim();
    atoms.add(
      _Atom(match.start, match.end, (pieces, bold, italic) {
        if (!_isAddress(text, uri)) {
          pieces.add('$text (', bold: bold, italic: italic);
        }
        pieces.add(match[2]!, bold: bold, italic: italic, link: uri);
        if (!_isAddress(text, uri)) {
          pieces.add(')', bold: bold, italic: italic);
        }
      }),
    );
  }
  for (final (:start, :end, :uri) in linksIn(line)) {
    if (!isFree(start, end)) continue;
    final text = line.substring(start, end);
    atoms.add(
      _Atom(
        start,
        end,
        (pieces, bold, italic) =>
            pieces.add(text, bold: bold, italic: italic, link: uri),
      ),
    );
  }
  for (final (:start, :end, :pubkey, :address) in mentionsIn(line)) {
    if (!isFree(start, end)) continue;
    final text = line.substring(start, end);
    atoms.add(
      _Atom(
        start,
        end,
        (pieces, bold, italic) => pieces.add(
          text,
          bold: bold,
          italic: italic,
          link: address,
          person: pubkey,
        ),
      ),
    );
  }
  return atoms;
}

/// Whether [text] says no more than the address of [uri].
bool _isAddress(String text, Uri uri) {
  String bare(String address) => address
      .toLowerCase()
      .replaceFirst(_scheme, '')
      .replaceFirst(_trailingSlashes, '');
  return bare(text) == bare('$uri');
}

typedef _Run = ({String mark, int start, int end});

/// The marks of bold and italics that pair up, outside of [atomAt]. A mark
/// closes the last one of its length that opened before it.
List<(_Run, _Run)> _emphasesIn(String line, List<_Atom?> atomAt) {
  final pairs = <(_Run, _Run)>[];
  final opened = <_Run>[];
  var at = 0;
  while (at < line.length) {
    final mark = line[at];
    if (atomAt[at] != null || (mark != '*' && mark != '_')) {
      at++;
      continue;
    }
    var end = at + 1;
    while (end < line.length && line[end] == mark && atomAt[end] == null) {
      end++;
    }
    final run = (mark: mark, start: at, end: end);
    at = end;
    if (end - run.start > 3) continue;
    final before = run.start > 0 ? line[run.start - 1] : null;
    final after = end < line.length ? line[end] : null;
    bool isSpace(String char) => char.trim().isEmpty;
    final canClose =
        before != null &&
        !isSpace(before) &&
        (after == null || !_letterOrFigure.hasMatch(after));
    final canOpen =
        after != null &&
        !isSpace(after) &&
        (before == null || !_letterOrFigure.hasMatch(before));
    if (canClose) {
      final opening = opened.lastIndexWhere(
        (open) => open.mark == mark && open.end - open.start == end - run.start,
      );
      if (opening >= 0) {
        pairs.add((opened[opening], run));
        opened.removeRange(opening, opened.length);
        continue;
      }
    }
    if (canOpen) opened.add(run);
  }
  return pairs;
}

/// A part of a line that shows as a whole: code, a link or a person.
class _Atom {
  final int start, end;
  final void Function(_Pieces pieces, bool bold, bool italic) show;

  _Atom(this.start, this.end, this.show);
}

typedef _Look = ({
  bool bold,
  bool italic,
  bool code,
  Uri? link,
  String? person,
});

/// The pieces of a text, each as long as its look stays the same.
class _Pieces {
  final _done = <MarkdownPiece>[];
  final _text = StringBuffer();
  _Look? _look;

  void add(
    String text, {
    bool bold = false,
    bool italic = false,
    bool code = false,
    Uri? link,
    String? person,
  }) {
    if (text.isEmpty) return;
    final look = (
      bold: bold,
      italic: italic,
      code: code,
      link: link,
      person: person,
    );
    // two links side by side open two pages
    if (look != _look || link != null) _flush();
    _look = look;
    _text.write(text);
  }

  void _flush() {
    final look = _look;
    if (look == null || _text.isEmpty) return;
    _done.add(
      MarkdownPiece(
        _text.toString(),
        bold: look.bold,
        italic: look.italic,
        code: look.code,
        link: look.link,
        person: look.person,
      ),
    );
    _text.clear();
  }

  List<MarkdownPiece> done() {
    _flush();
    return _done;
  }
}
