import 'package:dostr_bip340/dostr_bip340.dart';
import 'package:dostr_core/dostr_core.dart';
import 'package:dostr_nip59/dostr_nip59.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:iolite/src/chat/models.dart';
import 'package:iolite/src/push/message_notifications.dart';

import 'chat_devices.dart';

void main() {
  useChatDevices();

  /// The id of the message.
  Future<String> write(NostrSigner from, String text, {required int at}) async {
    final rumor = Nip01Event(
      pubkey: from.publicKey,
      kind: kChatMessageKind,
      tags: [
        ['p', alice.publicKey],
      ],
      content: text,
      createdAt: at,
    );
    relay.publish(
      await GiftWrap(
        signer: () => from,
        eventVerifier: Bip340EventVerifier(),
        signerFactory: const Bip340SignerFactory(),
      ).toGiftWrap(rumor: rumor, recipientPubkey: alice.publicKey),
    );
    return rumor.id;
  }

  test('a message someone writes once the chat runs arrives once', () async {
    final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final a = await open(identity: alice, dataKeys: [aliceData]);
    final arrivals = Arrivals(a.chat, since: now);

    // a launch does not ring for what it missed
    final missed = await write(bob, 'missed', at: now - 60);
    await until(() => a.chat.holds(missed));
    expect(arrivals.take(), isEmpty);

    final fresh = await write(bob, 'new', at: now + 1);
    await until(() => a.chat.holds(fresh));
    expect(arrivals.take(), [a.chat.conversations.single]);
    expect(arrivals.take(), isEmpty);

    await a.chat.send({bob.publicKey}, 'mine');
    expect(arrivals.take(), isEmpty);

    a.chat.setBlocked(bob.publicKey, true);
    final hidden = await write(bob, 'blocked', at: now + 2);
    await until(() => a.chat.holds(hidden));
    expect(arrivals.take(), isEmpty);
  });
}
