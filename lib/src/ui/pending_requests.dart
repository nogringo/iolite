import 'dart:async';

import 'package:dostr_core/dostr_core.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../services.dart';
import 'theme.dart';

/// What waits for the user in their signers: the requests of the identity
/// and of the data keys, and the page where a bunker asks for approval.
class PendingRequests extends StatefulWidget {
  final Services services;

  const PendingRequests({super.key, required this.services});

  @override
  State<PendingRequests> createState() => _PendingRequestsState();
}

class _PendingRequestsState extends State<PendingRequests> {
  late final StreamSubscription<String> _authUrls;
  String? _authUrl;
  var _copied = false;

  @override
  void initState() {
    super.initState();
    _authUrls = widget.services.bunkerAuthUrls.listen(
      (url) => setState(() {
        _authUrl = url;
        _copied = false;
      }),
    );
  }

  @override
  void dispose() {
    _authUrls.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ValueListenableBuilder(
    valueListenable: widget.services.session,
    builder: (context, session, _) {
      if (session == null) return const SizedBox.shrink();
      return ListenableBuilder(
        listenable: session,
        builder: (context, _) => Positioned(
          left: 16,
          right: 16,
          bottom: 16,
          child: Align(
            alignment: Alignment.bottomRight,
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 380),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (_authUrl != null) _authCard(_authUrl!),
                  _Waiting(signer: session.account, axis: KeyAxis.identity),
                  for (final signer
                      in session.dataSigners?.all ?? const <NostrSigner>[])
                    _Waiting(signer: signer, axis: KeyAxis.data),
                ],
              ),
            ),
          ),
        ),
      );
    },
  );

  Widget _authCard(String url) => Card(
    child: Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 8, 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text('Your bunker asks you to approve at:'),
          SelectableText(url, maxLines: 2),
          Row(
            mainAxisAlignment: MainAxisAlignment.end,
            children: [
              TextButton(
                onPressed: () => setState(() => _authUrl = null),
                child: const Text('Dismiss'),
              ),
              TextButton.icon(
                icon: Icon(_copied ? Icons.check : Icons.copy, size: 16),
                label: Text(_copied ? 'Copied' : 'Copy address'),
                onPressed: () async {
                  await Clipboard.setData(ClipboardData(text: url));
                  if (mounted) setState(() => _copied = true);
                },
              ),
            ],
          ),
        ],
      ),
    ),
  );
}

class _Waiting extends StatelessWidget {
  final NostrSigner signer;
  final KeyAxis axis;

  const _Waiting({required this.signer, required this.axis});

  @override
  Widget build(BuildContext context) => StreamBuilder(
    key: ObjectKey(signer),
    stream: signer.pendingRequestsStream,
    initialData: signer.pendingRequests,
    builder: (context, snapshot) {
      final requests = snapshot.data ?? const [];
      if (requests.isEmpty) return const SizedBox.shrink();
      final what = axis == KeyAxis.identity ? 'identity' : 'data key';
      return Card(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 4, 8, 4),
          child: Row(
            children: [
              KeyMark(axis),
              const SizedBox(width: 12),
              Expanded(
                child: Text(
                  requests.length == 1
                      ? 'Your $what signer has 1 request waiting'
                      : 'Your $what signer has ${requests.length} requests '
                            'waiting',
                ),
              ),
              TextButton(
                onPressed: () {
                  for (final request in requests) {
                    signer.cancelRequest(request.id);
                  }
                },
                child: const Text('Cancel'),
              ),
            ],
          ),
        ),
      );
    },
  );
}
