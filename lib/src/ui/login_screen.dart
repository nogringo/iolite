import 'package:material_ui/material_ui.dart';

import '../config.dart';
import '../services.dart';
import 'centered_scroll.dart';
import 'create_identity_screen.dart';
import 'signer_form.dart';
import 'theme.dart';

class LoginScreen extends StatelessWidget {
  final Services services;

  const LoginScreen({super.key, required this.services});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      // pushed over a session to add an account, it needs a way back
      appBar: Navigator.of(context).canPop() ? AppBar() : null,
      body: SafeArea(
        child: CenteredScroll(
          maxWidth: 440,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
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
              Text(
                'Private messages on Nostr. Your identity signs what '
                'others read. A separate key keeps what only you read.',
                style: theme.textTheme.bodyLarge,
              ),
              const SizedBox(height: 28),
              Semantics(
                header: true,
                child: Text('Log in', style: theme.textTheme.titleLarge),
              ),
              const SizedBox(height: 4),
              SignerForm(
                services: services,
                axis: KeyAxis.identity,
                onSigner: (picked) async {
                  await services.login(picked.signer);
                  if (context.mounted) {
                    Navigator.of(context).popUntil((route) => route.isFirst);
                  }
                },
              ),
              const Divider(height: 32),
              Row(
                children: [
                  const Expanded(child: Text('New to Nostr?')),
                  OutlinedButton(
                    onPressed: () => Navigator.of(context).push(
                      MaterialPageRoute<void>(
                        builder: (_) =>
                            CreateIdentityScreen(services: services),
                      ),
                    ),
                    child: const Text('Create an identity'),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}
