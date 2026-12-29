import 'package:material_ui/material_ui.dart';

import '../services.dart';
import 'l10n.dart';
import 'profile_widgets.dart';

/// The address of [relay] without its scheme, unless that is `ws://`: the
/// connection is not encrypted then.
String shownRelay(String relay) =>
    relay.startsWith('wss://') ? relay.substring('wss://'.length) : relay;

/// The address of [server] without its scheme, unless that is `http://`.
String shownServer(String server) => server.startsWith('https://')
    ? server.substring('https://'.length)
    : server;

/// The one of [relays] that runs at the address of [server], if any.
String? relayAt(String server, Iterable<String> relays) {
  final Uri(:scheme, :authority) = Uri.parse(server);
  final origin = (scheme == 'https' ? 'wss' : 'ws', authority);
  return relays.where((relay) {
    final Uri(:scheme, :authority) = Uri.parse(relay);
    return (scheme, authority) == origin;
  }).firstOrNull;
}

/// A relay, the way it presents itself (NIP-11). Nothing of that is verified,
/// and many share a name: the address always shows.
class RelayTile extends StatelessWidget {
  final Services services;
  final String relay;

  /// Shown as its address.
  final String? address;

  /// Shown when the relay has no picture.
  final IconData icon;

  /// Whether to show what the relay says it is for, and who runs it.
  final bool detailed;

  /// Whether its list is about to lose the relay.
  final bool isLeaving;

  /// Shown under what the relay says.
  final List<Widget> children;

  /// Shown at the end of the row.
  final List<Widget> actions;

  const RelayTile({
    super.key,
    required this.services,
    required this.relay,
    this.address,
    this.icon = Icons.dns_outlined,
    this.detailed = true,
    this.isLeaving = false,
    this.children = const [],
    this.actions = const [],
  });

  static final _pubkey = RegExp(r'^[0-9a-f]{64}$');

  /// [text] on one line, null when it says nothing.
  static String? _line(String? text) {
    final line = text?.trim().replaceAll(RegExp(r'\s+'), ' ');
    return line == '' ? null : line;
  }

  @override
  Widget build(BuildContext context) => FutureBuilder(
    // or the relay that takes the place of another would show its name
    key: ValueKey(relay),
    future: services.relayInfo.getRelayInfo(relay),
    builder: (context, snapshot) {
      final theme = Theme.of(context);
      final secondary = theme.textTheme.bodySmall?.copyWith(
        color: theme.colorScheme.onSurfaceVariant,
      );
      final title = isLeaving
          ? theme.textTheme.titleSmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
              decoration: TextDecoration.lineThrough,
            )
          : theme.textTheme.titleSmall;
      final info = snapshot.data;
      final said = _line(info?.name);
      final name = said == Uri.tryParse(relay)?.host ? null : said;
      final description = _line(info?.description);
      final operator = info?.pubkey;
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 6),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Opacity(
              opacity: isLeaving ? 0.5 : 1,
              child: _TileIcon(icon, url: info?.icon),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: ConstrainedBox(
                // an address alone sits at the middle of the icon
                constraints: const BoxConstraints(minHeight: _TileIcon.side),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  mainAxisAlignment: MainAxisAlignment.center,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (name != null)
                      Text(
                        name,
                        style: title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    Text(
                      address ?? shownRelay(relay),
                      style: name == null ? title : secondary,
                    ),
                    if (detailed && description != null && description != said)
                      Text(
                        description,
                        style: secondary,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      ),
                    if (detailed &&
                        operator != null &&
                        _pubkey.hasMatch(operator))
                      Padding(
                        padding: const EdgeInsets.only(top: 4),
                        child: Row(
                          children: [
                            Avatar(
                              profiles: services.profiles,
                              pubkey: operator,
                              radius: 8,
                            ),
                            const SizedBox(width: 6),
                            Expanded(
                              child: ProfileName(
                                profiles: services.profiles,
                                pubkey: operator,
                                style: secondary,
                                sentence: context.l10n.relayRunBy,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ...children,
                  ],
                ),
              ),
            ),
            ...actions,
          ],
        ),
      );
    },
  );
}

/// A file server, laid out as a [RelayTile]. It has no way to present itself,
/// unless one of [relays] runs at its address and does it for both.
class FileServerTile extends StatelessWidget {
  final Services services;
  final String server;
  final Iterable<String> relays;

  /// Shown under the address.
  final Widget? note;

  /// Shown at the end of the row.
  final List<Widget> actions;

  const FileServerTile({
    super.key,
    required this.services,
    required this.server,
    this.relays = const [],
    this.note,
    this.actions = const [],
  });

  static const _icon = Icons.folder_outlined;

  @override
  Widget build(BuildContext context) {
    if (relayAt(server, relays) case final relay?) {
      return RelayTile(
        services: services,
        relay: relay,
        address: shownServer(server),
        icon: _icon,
        detailed: false,
        actions: actions,
        children: [?note],
      );
    }
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Row(
        children: [
          const _TileIcon(_icon),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  shownServer(server),
                  style: Theme.of(context).textTheme.titleSmall,
                ),
                ?note,
              ],
            ),
          ),
          ...actions,
        ],
      ),
    );
  }
}

/// The picture at [url], or [fallback]. Square, where the picture of a person
/// is round.
class _TileIcon extends StatelessWidget {
  final IconData fallback;
  final String? url;

  const _TileIcon(this.fallback, {this.url});

  static const side = 36.0;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final none = Icon(fallback, size: 18, color: scheme.onSurfaceVariant);
    final url = this.url;
    return ExcludeSemantics(
      child: Container(
        width: side,
        height: side,
        alignment: Alignment.center,
        clipBehavior: Clip.antiAlias,
        decoration: BoxDecoration(
          color: scheme.surfaceContainerHighest,
          borderRadius: BorderRadius.circular(10),
        ),
        child: url == null || !url.startsWith('https://')
            ? none
            : Image.network(
                url,
                width: side,
                height: side,
                fit: BoxFit.cover,
                errorBuilder: (_, _, _) => none,
                // most relays don't let a web page read their icon
                webHtmlElementStrategy: WebHtmlElementStrategy.fallback,
              ),
      ),
    );
  }
}
