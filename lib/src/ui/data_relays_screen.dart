import 'package:dostr_core/dostr_core.dart';
import 'package:material_ui/material_ui.dart';

import '../config.dart';
import '../services.dart';
import 'centered_scroll.dart';
import 'form_widgets.dart';
import 'identity_menu.dart';
import 'l10n.dart';
import 'pending_requests.dart';
import 'relay_note.dart';
import 'relay_tile.dart';
import 'relays_dialog.dart';
import 'theme.dart';
import 'window_header.dart';

/// The identity has no private relays (NIP-37) yet: the user picks where
/// their data goes.
class DataRelaysScreen extends StatefulWidget {
  final Session session;

  const DataRelaysScreen({super.key, required this.session});

  @override
  State<DataRelaysScreen> createState() => _DataRelaysScreenState();
}

class _DataRelaysScreenState extends State<DataRelaysScreen> {
  var _busy = false;
  String? _failure;

  Session get _session => widget.session;

  Future<void> _useRecommended() async {
    final l10n = context.l10n;
    setState(() {
      _busy = true;
      _failure = null;
    });
    try {
      await _session.setDataRelays(
        recommendedDataRelays.map(RelayUrl.parse).toList(),
      );
    } on Exception catch (e) {
      _failure = l10n.notSaved('$e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _chooseOthers() {
    final l10n = context.l10n;
    final messageRelays = _session.chat?.identityRelays ?? const <RelayUrl>[];
    showRelaysDialog(
      context,
      services: _session.services,
      title: l10n.dataRelays,
      helper: l10n.chooseDataRelaysAdvice,
      initial: const [],
      offered: {
        l10n.recommendedRelays: apartFrom(messageRelays, recommendedDataRelays),
      },
      folded: {l10n.otherDataRelays: apartFrom(messageRelays, otherDataRelays)},
      check: (relay) =>
          noteIfSilent(_session.services.relayManager, relay, l10n),
      onSave: _session.setDataRelays,
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l10n = context.l10n;
    return Scaffold(
      appBar: WindowHeader(
        child: AppBar(actions: [IdentityMenu(session: _session)]),
      ),
      body: SafeArea(
        child: BelowRequests(
          child: CenteredScroll(
            maxWidth: 480,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    const KeyMark(KeyAxis.data),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Semantics(
                        header: true,
                        child: Text(
                          l10n.chooseDataRelays,
                          style: theme.textTheme.headlineMedium,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 16),
                Text(l10n.chooseDataRelaysBody),
                const SizedBox(height: 12),
                Text(l10n.recommendedDataRelaysBody),
                const SizedBox(height: 12),
                for (final relay in recommendedDataRelays)
                  RelayTile(services: _session.services, relay: relay),
                const SizedBox(height: 20),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    FilledButton(
                      onPressed: _busy ? null : _useRecommended,
                      child: Text(l10n.useTheseRelays),
                    ),
                    TextButton(
                      onPressed: _busy ? null : _chooseOthers,
                      child: Text(l10n.chooseOtherRelays),
                    ),
                  ],
                ),
                if (_failure case final failure?) ...[
                  const SizedBox(height: 12),
                  ErrorText(failure),
                ],
                if (_busy) ...[
                  const SizedBox(height: 16),
                  LinearProgressIndicator(semanticsLabel: l10n.working),
                ],
                const SizedBox(height: 16),
                Text(
                  l10n.identityPublishesDataRelays,
                  style: theme.textTheme.bodySmall,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
