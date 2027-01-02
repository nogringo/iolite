import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';

import '../link_previews.dart';
import 'file_widgets.dart';
import 'l10n.dart';

/// What a page says of itself, or what file an address leads to, in the bubble
/// of the message that names it.
class LinkPreviewCard extends StatelessWidget {
  final LinkPreview preview;
  final Color foreground;
  final VoidCallback onOpen;

  const LinkPreviewCard({
    super.key,
    required this.preview,
    required this.foreground,
    required this.onOpen,
  });

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final image = preview.image;
    final title = !preview.isFile
        ? preview.title
        : preview.isVideo
        ? l10n.video
        : l10n.image;
    final description = switch (preview.bytes) {
      null => preview.description,
      final bytes => formatBytes(l10n, bytes),
    };
    final words = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          preview.site,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            color: foreground.withValues(alpha: 0.75),
            fontSize: 12,
            fontWeight: FontWeight.w500,
          ),
        ),
        if (title != null)
          Padding(
            padding: const EdgeInsets.only(top: 2),
            child: Text(
              title,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: foreground,
                fontSize: 14,
                fontWeight: FontWeight.w600,
                height: 1.3,
              ),
            ),
          ),
        if (description != null)
          Padding(
            padding: const EdgeInsets.only(top: 2),
            child: Text(
              description,
              maxLines: 3,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: foreground.withValues(alpha: 0.85),
                fontSize: 13,
                height: 1.35,
              ),
            ),
          ),
      ],
    );
    return ClipRRect(
      borderRadius: BorderRadius.circular(8),
      child: Material(
        color: foreground.withValues(alpha: 0.08),
        child: InkWell(
          onTap: onOpen,
          child: Container(
            decoration: BoxDecoration(
              border: Border(
                left: BorderSide(
                  color: foreground.withValues(alpha: 0.6),
                  width: 3,
                ),
              ),
            ),
            padding: const EdgeInsets.fromLTRB(10, 8, 10, 10),
            child: switch (image) {
              null when preview.isFile => Row(
                children: [
                  Icon(
                    preview.isVideo
                        ? Icons.play_circle_outline
                        : Icons.image_outlined,
                    size: 32,
                    color: foreground,
                  ),
                  const SizedBox(width: 10),
                  Expanded(child: words),
                  const SizedBox(width: 10),
                  Icon(
                    Icons.open_in_new,
                    size: 16,
                    color: foreground.withValues(alpha: 0.75),
                  ),
                ],
              ),
              null => words,
              _ when preview.hasBanner => Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                mainAxisSize: MainAxisSize.min,
                children: [
                  words,
                  const SizedBox(height: 8),
                  AspectRatio(
                    aspectRatio: preview.imageSize!.aspectRatio.clamp(1.3, 2.4),
                    child: _image(context, image),
                  ),
                ],
              ),
              _ => Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(child: words),
                  const SizedBox(width: 10),
                  SizedBox.square(dimension: 56, child: _image(context, image)),
                ],
              ),
            },
          ),
        ),
      ),
    );
  }

  Widget _image(BuildContext context, Uint8List bytes) => ClipRRect(
    borderRadius: BorderRadius.circular(6),
    child: Image.memory(
      bytes,
      fit: BoxFit.cover,
      cacheWidth: (400 * MediaQuery.devicePixelRatioOf(context)).round(),
      gaplessPlayback: true,
      excludeFromSemantics: true,
      errorBuilder: (_, _, _) => const SizedBox.shrink(),
    ),
  );
}
