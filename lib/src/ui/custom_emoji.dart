import 'package:material_ui/material_ui.dart';

/// The image of a custom emoji (NIP-30), or its `:shortcode:` when the image
/// does not come.
class CustomEmoji extends StatelessWidget {
  /// The `:shortcode:`, read out and shown in place of a missing image.
  final String emoji;
  final Uri image;
  final double size;
  final TextStyle? style;

  const CustomEmoji(
    this.emoji,
    this.image, {
    super.key,
    required this.size,
    this.style,
  });

  @override
  Widget build(BuildContext context) => Semantics(
    label: emoji,
    image: true,
    excludeSemantics: true,
    child: ConstrainedBox(
      constraints: BoxConstraints(maxWidth: size * 2),
      child: Image.network(
        '$image',
        height: size,
        fit: BoxFit.contain,
        errorBuilder: (_, _, _) => Text(emoji, style: style),
        // most servers don't let a web page read their images
        webHtmlElementStrategy: WebHtmlElementStrategy.fallback,
      ),
    ),
  );
}
