import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';

import '../config.dart';
import 'custom_emoji.dart';
import 'markdown.dart';

/// Opens [uri] in the browser of the device. False when it could not.
Future<bool> openLink(Uri uri) => _launch(uri);

/// Opens [uri] in the app of the device that takes its scheme. False when none
/// does, which a browser never tells.
Future<bool> openInApp(Uri uri) =>
    // a new tab would stay open, empty
    _launch(uri, webOnlyWindowName: '_self');

/// Opens the `nostr:` address [uri] of a post, in the app of the device that
/// takes these or else on a web page.
Future<bool> openPost(Uri uri) async =>
    await _leadsToAnotherApp(uri) && await openInApp(uri) ||
    await openLink(Uri.parse('$nostrPages/${uri.path}'));

/// iOS and macOS may give [uri] back to iolite, and a browser never tells
/// whether an app took it.
Future<bool> _leadsToAnotherApp(Uri uri) async =>
    !kIsWeb &&
    switch (defaultTargetPlatform) {
      // canLaunchUrl only knows the schemes the manifest names
      TargetPlatform.android => true,
      TargetPlatform.linux || TargetPlatform.windows => await canLaunchUrl(uri),
      _ => false,
    };

Future<bool> _launch(Uri uri, {String? webOnlyWindowName}) async {
  try {
    return await launchUrl(
      uri,
      mode: LaunchMode.externalApplication,
      webOnlyWindowName: webOnlyWindowName,
    );
  } on PlatformException {
    return false;
  }
}

/// A text drawn with its markdown, whose web addresses and people open when
/// tapped. See [markdownOf].
class LinkText extends StatefulWidget {
  final String text;
  final TextStyle style;
  final void Function(Uri uri) onOpen;

  /// What shows in place of the address of a person.
  final String Function(String pubkey) nameOf;

  /// The images shown in place of `:shortcode:`, by shortcode (NIP-30).
  final Map<String, Uri> emojis;

  /// Whether one can select it. A text one can select keeps the long press
  /// and the drag of a finger for itself.
  final bool selectable;

  const LinkText(
    this.text, {
    super.key,
    required this.style,
    required this.onOpen,
    required this.nameOf,
    this.emojis = const {},
    this.selectable = true,
  });

  @override
  State<LinkText> createState() => _LinkTextState();
}

class _LinkTextState extends State<LinkText> {
  // the colon after the shortcode may open the next one
  static final _shortcodes = RegExp(r':([A-Za-z0-9_-]+)(?=:)');

  late List<MarkdownPiece> _pieces;

  /// One for each piece that is a link.
  late List<TapGestureRecognizer?> _taps;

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
    _pieces = markdownOf(widget.text);
    _taps = [
      for (final piece in _pieces)
        if (piece.link case final uri?)
          TapGestureRecognizer()..onTap = () => widget.onOpen(uri)
        else
          null,
    ];
  }

  void _forget() {
    for (final tap in _taps) {
      tap?.dispose();
    }
  }

  /// [text], with the custom emojis it names in place of their shortcodes.
  List<InlineSpan> _withEmojis(String text, TextStyle style) {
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
              style: style,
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
    final style = widget.style;
    if (_pieces.every((piece) => piece.isPlain) && widget.emojis.isEmpty) {
      final text = _pieces.map((piece) => piece.text).join();
      return widget.selectable
          ? SelectableText(text, style: style)
          : Text(text, style: style);
    }
    final spans = <InlineSpan>[
      for (final (index, piece) in _pieces.indexed)
        if (piece.link != null)
          TextSpan(
            text: switch (piece.person) {
              null => piece.text,
              final person => widget.nameOf(person),
            },
            style: _lookOf(piece).copyWith(
              decoration: TextDecoration.underline,
              decorationColor: style.color,
            ),
            mouseCursor: SystemMouseCursors.click,
            recognizer: _taps[index],
          )
        else if (piece.code)
          TextSpan(text: piece.text, style: _lookOf(piece))
        else
          TextSpan(
            style: _lookOf(piece),
            children: _withEmojis(piece.text, style.merge(_lookOf(piece))),
          ),
    ];
    final text = TextSpan(children: spans);
    return widget.selectable
        ? SelectableText.rich(text, style: style)
        : Text.rich(text, style: style);
  }

  TextStyle _lookOf(MarkdownPiece piece) => TextStyle(
    fontWeight: piece.bold ? FontWeight.w700 : null,
    fontStyle: piece.italic ? FontStyle.italic : null,
    fontFamily: piece.code ? 'Roboto Mono' : null,
    fontSize: piece.code ? (widget.style.fontSize ?? 14) * 0.9 : null,
    backgroundColor: piece.code
        ? widget.style.color?.withValues(alpha: 0.12)
        : null,
  );
}
