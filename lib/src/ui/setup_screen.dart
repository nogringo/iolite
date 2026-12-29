import 'package:dostr_core/dostr_core.dart';
import 'package:material_ui/material_ui.dart';

import '../services.dart';
import 'backup_dialog.dart';
import 'centered_scroll.dart';
import 'form_widgets.dart';
import 'identity_menu.dart';
import 'l10n.dart';
import 'pending_requests.dart';
import 'profile_widgets.dart';
import 'relay_tile.dart';
import 'signer_form.dart';
import 'theme.dart';
import 'window_header.dart';

/// First launch: the identity has no data key for messages yet, and iolite
/// could not make one without asking.
class SetupScreen extends StatefulWidget {
  final Session session;

  const SetupScreen({super.key, required this.session});

  @override
  State<SetupScreen> createState() => _SetupScreenState();
}

class _SetupScreenState extends State<SetupScreen> {
  var _busy = false;
  String? _error;

  Session get _session => widget.session;

  Future<void> _continue() async {
    final l10n = context.l10n;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await _session.setUp();
    } on SignerRequestException catch (e) {
      _error = l10n.signerDidNotAnswer('$e');
    } on Exception catch (e) {
      _error = l10n.notSaved('$e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _useOwnKey() => Navigator.of(
    context,
  ).push(MaterialPageRoute<void>(builder: (_) => _OwnDataKeyScreen(_session)));

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l10n = context.l10n;
    final silent = _session.silentRelays;
    return Scaffold(
      appBar: WindowHeader(
        child: AppBar(actions: [IdentityMenu(session: _session)]),
      ),
      body: SafeArea(
        child: BelowRequests(
          child: CenteredScroll(
            maxWidth: 440,
            alignment: const Alignment(0, -0.2),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Semantics(
                  header: true,
                  child: Text(
                    l10n.lastStep,
                    style: theme.textTheme.headlineMedium,
                  ),
                ),
                const SizedBox(height: 12),
                _Account(_session),
                const SizedBox(height: 16),
                Text(l10n.lastStepBody, style: theme.textTheme.bodyLarge),
                if (!holdsIdentityKey(_session)) ...[
                  const SizedBox(height: 8),
                  Text(
                    l10n.signerAsksToApprove,
                    style: theme.textTheme.bodyLarge,
                  ),
                ],
                if (silent.isNotEmpty) ...[
                  const SizedBox(height: 20),
                  _SilentRelays(
                    relays: silent,
                    onRetry: _busy ? null : _session.refresh,
                  ),
                ],
                const SizedBox(height: 24),
                FilledButton(
                  onPressed: _busy ? null : _continue,
                  child: Text(l10n.continueSetup),
                ),
                if (_error case final error?) ...[
                  const SizedBox(height: 12),
                  ErrorText(error),
                ],
                if (_busy) ...[
                  const SizedBox(height: 16),
                  LinearProgressIndicator(semanticsLabel: l10n.working),
                ],
                const SizedBox(height: 12),
                TextButton(
                  onPressed: _busy ? null : _useOwnKey,
                  child: Text(l10n.haveDataKey),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Says that a list of data keys may be on relays that did not answer, which
/// a new one would replace.
class _SilentRelays extends StatelessWidget {
  final List<RelayUrl> relays;
  final VoidCallback? onRetry;

  const _SilentRelays({required this.relays, required this.onRetry});

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return Card(
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              l10n.relaysSilentAtSetup(
                relays.length,
                relays.map(shownRelay).join(', '),
              ),
            ),
            const SizedBox(height: 4),
            Align(
              alignment: AlignmentDirectional.centerEnd,
              child: TextButton(onPressed: onRetry, child: Text(l10n.tryAgain)),
            ),
          ],
        ),
      ),
    );
  }
}

/// Which identity is logged in, for a user who has several.
class _Account extends StatelessWidget {
  final Session session;

  const _Account(this.session);

  @override
  Widget build(BuildContext context) {
    final profiles = session.services.profiles;
    return Row(
      children: [
        Avatar(profiles: profiles, pubkey: session.pubkey, radius: 12),
        const SizedBox(width: 8),
        Flexible(
          child: ProfileName(profiles: profiles, pubkey: session.pubkey),
        ),
      ],
    );
  }
}

/// Points at a data key the user already has.
class _OwnDataKeyScreen extends StatelessWidget {
  final Session session;

  const _OwnDataKeyScreen(this.session);

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l10n = context.l10n;
    return Scaffold(
      appBar: WindowHeader(child: AppBar()),
      body: SafeArea(
        child: BelowRequests(
          child: CenteredScroll(
            maxWidth: 480 + 2 * SignerForm.gutter,
            padding: const EdgeInsets.symmetric(
              horizontal: 24 - SignerForm.gutter,
              vertical: 24,
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Padding(
                  padding: SignerForm.inset,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Semantics(
                        header: true,
                        child: Text(
                          l10n.messagesBackup,
                          style: theme.textTheme.headlineMedium,
                        ),
                      ),
                      if (!holdsIdentityKey(session)) ...[
                        const SizedBox(height: 8),
                        Text(l10n.signerAsksToApprove),
                      ],
                    ],
                  ),
                ),
                const SizedBox(height: 16),
                SignerForm(
                  services: session.services,
                  axis: KeyAxis.data,
                  identityPubkey: session.pubkey,
                  onSigner: (picked) async {
                    await session.setUpDataKey(
                      picked.signer,
                      bunker: picked.bunker,
                    );
                    if (context.mounted) Navigator.of(context).pop();
                  },
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
