import 'package:material_ui/material_ui.dart';

import '../services.dart';
import 'centered_scroll.dart';
import 'signer_form.dart';
import 'theme.dart';
import 'window_header.dart';

/// Logs in an identity that exists already.
class SignInScreen extends StatelessWidget {
  final Services services;

  const SignInScreen({super.key, required this.services});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: WindowHeader(child: AppBar()),
      body: SafeArea(
        child: CenteredScroll(
          maxWidth: 440 + 2 * SignerForm.gutter,
          padding: const EdgeInsets.symmetric(
            horizontal: 24 - SignerForm.gutter,
            vertical: 24,
          ),
          alignment: const Alignment(0, -0.2),
          child: SignerForm(
            services: services,
            axis: KeyAxis.identity,
            onSigner: (picked) async {
              await services.login(picked.signer, dataKeys: picked.dataKeys);
              if (context.mounted) {
                Navigator.of(context).popUntil((route) => route.isFirst);
              }
            },
          ),
        ),
      ),
    );
  }
}
