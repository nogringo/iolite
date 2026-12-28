import 'package:collection/collection.dart' show IterableExtension;
import 'package:dostr_core/dostr_core.dart';

import 'chat/models.dart';

/// How many events one deletion names: more would not fit the events a relay
/// takes.
const kMaxDeleted = 400;

/// What a deletion (NIP-09) names: the `e` or `a` tag, and the kind behind it.
typedef DeletionTarget = ({String tag, String value, int kind});

DeletionTarget targetOfId(String eventId, int kind) =>
    (tag: 'e', value: eventId, kind: kind);

/// Every version of what [pubkey] rewrites.
DeletionTarget targetOfAddress(int kind, String pubkey, [String d = '']) =>
    (tag: 'a', value: '$kind:$pubkey:$d', kind: kind);

/// The id of [event], and its address when it has one: a relay may hold
/// another version, or not follow `a` tags.
List<DeletionTarget> targetsOf(Nip01Event event) => [
  targetOfId(event.id, event.kind),
  if (EventKindClassification.isReplaceableKind(event.kind))
    targetOfAddress(event.kind, event.pubkey, event.dTag ?? ''),
];

/// Has [signer] ask to delete [targets]: one signature for every
/// [kMaxDeleted] of them. An address loses its versions up to [createdAt], now
/// by default.
Future<List<Nip01Event>> signDeletions(
  NostrSigner signer,
  Iterable<DeletionTarget> targets, {
  int? createdAt,
}) async => [
  for (final some in targets.slices(kMaxDeleted))
    await signer.sign(
      Nip01Event(
        pubkey: signer.publicKey,
        kind: kDeletionKind,
        tags: [
          for (final target in some) [target.tag, target.value],
          for (final kind in {for (final target in some) target.kind})
            ['k', '$kind'],
        ],
        content: '',
        createdAt: createdAt,
      ),
    ),
];
