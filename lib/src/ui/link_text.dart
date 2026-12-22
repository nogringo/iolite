import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';

import 'custom_emoji.dart';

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

/// Opens [uri] in the browser of the device. False when it could not.
Future<bool> openLink(Uri uri) async {
  try {
    return await launchUrl(uri, mode: LaunchMode.externalApplication);
  } on PlatformException {
    return false;
  }
}

/// A text one can select, whose web addresses open when tapped.
class LinkText extends StatefulWidget {
  final String text;
  final TextStyle style;
  final void Function(Uri uri) onOpen;

  /// The images shown in place of `:shortcode:`, by shortcode (NIP-30).
  final Map<String, Uri> emojis;

  const LinkText(
    this.text, {
    super.key,
    required this.style,
    required this.onOpen,
    this.emojis = const {},
  });

  @override
  State<LinkText> createState() => _LinkTextState();
}

class _LinkTextState extends State<LinkText> {
  // the colon after the shortcode may open the next one
  static final _shortcodes = RegExp(r':([A-Za-z0-9_-]+)(?=:)');

  late List<TextLink> _links;
  late List<TapGestureRecognizer> _taps;

  @override
  void initState() {
    super.initState();
    _find();
  }

  @override
  void didUpdateWidget(LinkText oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.text == oldWidget.text) return;
    _forget();
    _find();
  }

  @override
  void dispose() {
    _forget();
    super.dispose();
  }

  void _find() {
    _links = linksIn(widget.text);
    _taps = [
      for (final link in _links)
        TapGestureRecognizer()..onTap = () => widget.onOpen(link.uri),
    ];
  }

  void _forget() {
    for (final tap in _taps) {
      tap.dispose();
    }
  }

  /// [text], with the custom emojis it names in place of their shortcodes.
  List<InlineSpan> _withEmojis(String text) {
    final emojis = widget.emojis;
    if (emojis.isEmpty) return [TextSpan(text: text)];
    final spans = <InlineSpan>[];
    var at = 0;
    for (final match in _shortcodes.allMatches(text)) {
      final image = emojis[match[1]];
      if (image == null || match.start < at) continue;
      final end = match.end + 1;
      spans
        ..add(TextSpan(text: text.substring(at, match.start)))
        ..add(
          WidgetSpan(
            alignment: PlaceholderAlignment.middle,
            child: CustomEmoji(
              text.substring(match.start, end),
              image,
              size: (widget.style.fontSize ?? 14) * 1.5,
              style: widget.style,
            ),
          ),
        );
      at = end;
    }
    spans.add(TextSpan(text: text.substring(at)));
    return spans;
  }

  @override
  Widget build(BuildContext context) {
    final text = widget.text;
    if (_links.isEmpty && widget.emojis.isEmpty) {
      return SelectableText(text, style: widget.style);
    }
    final spans = <InlineSpan>[];
    var at = 0;
    for (final (index, (:start, :end, uri: _)) in _links.indexed) {
      spans
        ..addAll(_withEmojis(text.substring(at, start)))
        ..add(
          TextSpan(
            text: text.substring(start, end),
            style: TextStyle(
              decoration: TextDecoration.underline,
              decorationColor: widget.style.color,
            ),
            mouseCursor: SystemMouseCursors.click,
            recognizer: _taps[index],
          ),
        );
      at = end;
    }
    spans.addAll(_withEmojis(text.substring(at)));
    return SelectableText.rich(TextSpan(children: spans), style: widget.style);
  }
}
