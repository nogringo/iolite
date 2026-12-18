import 'dart:convert';

import 'package:dostr_core/dostr_core.dart';
import 'package:dostr_fetchers/dostr_fetchers.dart';
import 'package:dostr_publish_queue/dostr_publish_queue.dart';
import 'package:dostr_url_set/dostr_url_set.dart';

import '../config.dart';
import '../storage/local_store.dart';
import 'data_key_list.dart';

sealed class DataKeyListState {
  const DataKeyListState();
}

final class DataKeyListFound extends DataKeyListState {
  final DataKeyList list;
  const DataKeyListFound(this.list);
}

/// Relays answered and none holds a list.
final class DataKeyListMissing extends DataKeyListState {
  const DataKeyListMissing();
}

enum DataKeyListProblem { relaysNotRead, notDecrypted, malformed }

/// No relay answered, or the identity did not decrypt the list.
final class DataKeyListUnknown extends DataKeyListState {
  final DataKeyListProblem problem;

  /// What the relays, the signer or the parser said, in English.
  final String detail;

  const DataKeyListUnknown(this.problem, this.detail);
}

/// Reads and writes the data key list of one identity.
///
/// The decrypted list is kept locally, so the identity decrypts each version
/// once per device.
class DataKeyListRepository {
  final LocalStore store;
  final NostrSigner identity;
  final PublishQueue queue;

  /// Finds the list on the write relays of the identity.
  final OutboxFetcher fetcher;

  static const _current = 'current';

  DataKeyListRepository({
    required this.store,
    required this.identity,
    required this.queue,
    required RelayReqs reqs,
    required Nip65Fetcher nip65Fetcher,
  }) : fetcher = OutboxFetcher(
         reqs: reqs,
         kind: kDataKeyListKind,
         name: 'data-keys',
         nip65Fetcher: nip65Fetcher,
         relays: [
           ...defaultIndexerRelays,
           ...fallbackRelays.map(RelayUrl.parse),
         ],
       );

  Future<({DataKeyList list, int createdAt})?> _cached() async {
    final saved = await store.read(Tables.dataKeyList, _current);
    if (saved == null) return null;
    if (jsonDecode(saved) case {
      'plaintext': final String plaintext,
      'createdAt': final int createdAt,
    }) {
      return (
        list: DataKeyList.fromJsonString(plaintext),
        createdAt: createdAt,
      );
    }
    return null;
  }

  Future<DataKeyList?> cached() async => (await _cached())?.list;

  /// Asks the relays, and the identity only for a version newer than the
  /// cached one.
  Future<DataKeyListState> refresh() async {
    final cached = await _cached();
    final lookup = await fetcher.lookup(identity.publicKey);
    switch (lookup) {
      case EventFound(:final event)
          when cached == null || event.createdAt > cached.createdAt:
        final DataKeyList list;
        try {
          list = DataKeyList.fromJsonString(
            await identity.decryptNip44(
              ciphertext: event.content,
              senderPubkey: identity.publicKey,
            ),
          );
        } on SignerRequestException catch (e) {
          return cached == null
              ? DataKeyListUnknown(DataKeyListProblem.notDecrypted, '$e')
              : DataKeyListFound(cached.list);
        } on FormatException catch (e) {
          return DataKeyListUnknown(DataKeyListProblem.malformed, e.message);
        }
        await _remember(list, event.createdAt);
        return DataKeyListFound(list);
      case EventUnavailable(:final reason) when cached == null:
        return DataKeyListUnknown(DataKeyListProblem.relaysNotRead, reason);
      case EventNotFound() when cached == null:
        return const DataKeyListMissing();
      default:
        return DataKeyListFound(cached!.list);
    }
  }

  /// Costs the identity one encryption and one signature.
  Future<void> publish(DataKeyList list) async {
    final previous = await _cached();
    final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final createdAt = previous == null || now > previous.createdAt
        ? now
        : previous.createdAt + 1;
    final event = await identity.sign(
      Nip01Event(
        pubkey: identity.publicKey,
        kind: kDataKeyListKind,
        createdAt: createdAt,
        content: await identity.encryptNip44(
          plaintext: list.toJsonString(),
          recipientPubkey: identity.publicKey,
        ),
      ),
    );
    await _remember(list, event.createdAt);
    await queue.publish(
      event,
      relaySet: UrlSet.fallback([
        UrlSet.outbox(identity.publicKey),
        const UrlSet.explicit(fallbackRelays),
      ]),
      account: identity.publicKey,
    );
  }

  Future<void> _remember(DataKeyList list, int createdAt) =>
      store.write(Tables.dataKeyList, {
        _current: jsonEncode({
          'plaintext': list.toJsonString(),
          'createdAt': createdAt,
        }),
      });
}
