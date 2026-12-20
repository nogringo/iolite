import 'package:dostr_core/dostr_core.dart';
import 'package:dostr_publish_queue/dostr_publish_queue.dart';
import 'package:dostr_url_set/dostr_url_set.dart';

const kVanishKind = 62;

/// A request to vanish (NIP-62): [relays] are asked to erase all that [signer]
/// published so far.
typedef VanishRequest = ({
  Nip01Event event,
  NostrSigner signer,
  List<RelayUrl> relays,
});

/// The request names [relays] alone, unless it is for every relay there is
/// with [everywhere]: then whoever gets it may pass it on.
Future<VanishRequest> signVanishRequest(
  NostrSigner signer,
  List<RelayUrl> relays, {
  bool everywhere = false,
}) async => (
  event: await signer.sign(
    Nip01Event(
      pubkey: signer.publicKey,
      kind: kVanishKind,
      tags: [
        if (everywhere)
          ['relay', 'ALL_RELAYS']
        else
          for (final relay in relays) ['relay', relay],
      ],
      content: '',
    ),
  ),
  signer: signer,
  relays: relays,
);

/// Sends [request] now, and waits for its relays to answer. How many accepted
/// it. [queue] asks again those that did not answer, unless nobody did.
Future<int> sendVanishRequest(
  VanishRequest request, {
  required RelayManager relayManager,
  required RelayPublishes publishes,
  required PublishQueue queue,
  Duration timeout = const Duration(seconds: 8),
}) async {
  final (:event, :signer, :relays) = request;
  var accepted = 0;
  final silent = <RelayUrl>[];
  Future<void> ask(RelayUrl relay) async {
    // a relay that just failed would not be tried otherwise
    final connection = await relayManager.connectRelay(
      relay,
      connectTimeout: timeout,
    );
    if (!connection.connected) return silent.add(relay);
    final sent = publishes.publish(
      event,
      relays: [relay],
      auth: AuthPolicy.allow(signer),
      timeout: timeout,
    );
    switch ((await sent.done)[relay]?.status) {
      case RelayPublishStatus.accepted:
        accepted++;
      case RelayPublishStatus.refused:
        break;
      default:
        silent.add(relay);
    }
  }

  await Future.wait(relays.map(ask));
  if (accepted > 0 && silent.isNotEmpty) {
    // under no account: erasing one drops what it had to send
    await queue.publish(event, relaySet: UrlSet.explicit(silent));
  }
  return accepted;
}
