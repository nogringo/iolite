import 'package:material_ui/material_ui.dart';

import '../nostr_posts.dart';
import 'l10n.dart';

/// A public post in the bubble of the message that cites it. It is not loaded:
/// the sender picks the relays its address names, which would learn when the
/// message is read.
class PostCard extends StatelessWidget {
  final PostKind kind;
  final Color foreground;
  final VoidCallback onOpen;

  const PostCard({
    super.key,
    required this.kind,
    required this.foreground,
    required this.onOpen,
  });

  @override
  Widget build(BuildContext context) {
    final faded = foreground.withValues(alpha: 0.75);
    return Material(
      color: foreground.withValues(alpha: 0.08),
      borderRadius: BorderRadius.circular(8),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onOpen,
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Row(
            children: [
              Icon(Icons.article_outlined, size: 20, color: faded),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  context.l10n.nostrPost(kind.name),
                  style: TextStyle(
                    color: foreground,
                    fontSize: 14,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              const SizedBox(width: 10),
              Icon(Icons.open_in_new, size: 16, color: faded),
            ],
          ),
        ),
      ),
    );
  }
}
