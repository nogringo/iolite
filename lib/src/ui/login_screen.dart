import 'package:dostr_nip19/dostr_nip19.dart';
import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

import '../browser_page.dart';
import '../config.dart';
import '../profiles.dart';
import '../services.dart';
import 'add_to_home_screen.dart';
import 'centered_scroll.dart';
import 'form_widgets.dart';
import 'l10n.dart';
import 'language_dialog.dart';
import 'link_text.dart';
import 'profile_widgets.dart';
import 'sign_in_screen.dart';
import 'theme.dart';
import 'window_header.dart';

/// One tap to an account for who has none, and the way in for who has a key.
class LoginScreen extends StatefulWidget {
  final Services services;

  const LoginScreen({super.key, required this.services});

  @override
  State<LoginScreen> createState() => _LoginScreenState();
}

class _LoginScreenState extends State<LoginScreen> {
  var _busy = false;
  String? _error;

  Services get _services => widget.services;

  Future<void> _create() async {
    final l10n = context.l10n;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await _services.createIdentity();
      if (mounted) Navigator.of(context).popUntil((route) => route.isFirst);
    } on Exception catch (e) {
      _error = l10n.notCreated('$e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _signIn() => Navigator.of(context).push(
    MaterialPageRoute<void>(builder: (_) => SignInScreen(services: _services)),
  );

  @override
  Widget build(BuildContext context) => ValueListenableBuilder(
    valueListenable: _services.links,
    builder: (context, link, _) =>
        _screen(context, inviter: link == null ? null : pubkeyIn(link)),
  );

  /// The link of [inviter] opens once there is an account to write from.
  Widget _screen(BuildContext context, {required String? inviter}) {
    final theme = Theme.of(context);
    final l10n = context.l10n;
    return Scaffold(
      appBar: WindowHeader(
        child: AppBar(
          actions: [
            IconButton(
              tooltip: l10n.language,
              icon: const Icon(Icons.language),
              onPressed: () => showLanguageDialog(context, _services.language),
            ),
          ],
        ),
      ),
      body: SafeArea(
        child: CenteredScroll(
          maxWidth: 400,
          alignment: const Alignment(0, -0.2),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  const KeyMark(KeyAxis.identity, size: 14),
                  const SizedBox(width: 6),
                  const KeyMark(KeyAxis.data, size: 14),
                  const SizedBox(width: 14),
                  Semantics(
                    header: true,
                    child: Text(appName, style: theme.textTheme.headlineMedium),
                  ),
                ],
              ),
              const SizedBox(height: 16),
              if (inviter != null) ...[
                _Invitation(profiles: _services.profiles, inviter: inviter),
                const SizedBox(height: 16),
              ],
              Text(l10n.loginIntro, style: theme.textTheme.bodyLarge),
              const SizedBox(height: 28),
              FilledButton(
                onPressed: _busy ? null : _create,
                child: Text(
                  _services.session.value == null
                      ? l10n.getStarted
                      : l10n.createAccount,
                ),
              ),
              const SizedBox(height: 8),
              Text(
                l10n.getStartedHint,
                textAlign: TextAlign.center,
                style: TextStyle(color: theme.colorScheme.onSurfaceVariant),
              ),
              const SizedBox(height: 24),
              if (BrowserPage.current.belongsOnHomeScreen &&
                  _services.session.value == null) ...[
                const HomeScreenOffer(),
                const SizedBox(height: 24),
              ],
              OutlinedButton(
                onPressed: _busy ? null : _signIn,
                child: Text(l10n.haveKey),
              ),
              if (kIsWeb && inviter != null) ...[
                const SizedBox(height: 8),
                TextButton(
                  onPressed: () =>
                      openInApp(Uri.parse('nostr:${Npub(inviter).encode()}')),
                  child: Text(l10n.openInstalledApp),
                ),
              ],
              if (_error case final error?) ...[
                const SizedBox(height: 12),
                ErrorText(error),
              ],
              if (_busy) ...[
                const SizedBox(height: 16),
                LinearProgressIndicator(semanticsLabel: l10n.working),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

class _Invitation extends StatelessWidget {
  final Profiles profiles;
  final String inviter;

  const _Invitation({required this.profiles, required this.inviter});

  @override
  Widget build(BuildContext context) => Row(
    children: [
      Avatar(profiles: profiles, pubkey: inviter, radius: 24),
      const SizedBox(width: 14),
      Expanded(
        child: ListenableBuilder(
          listenable: profiles,
          builder: (context, _) => Text(
            switch (profiles.known(inviter)?.name) {
              final name? => context.l10n.invitedBy(name),
              null => context.l10n.invited,
            },
            maxLines: 3,
            overflow: TextOverflow.ellipsis,
            style: Theme.of(context).textTheme.titleMedium,
          ),
        ),
      ),
    ],
  );
}
