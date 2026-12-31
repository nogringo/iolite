import 'package:dostr_nip46/dostr_nip46.dart';
import 'package:dostr_nip59/dostr_nip59.dart';

import '../calls/call_relays.dart';
import '../calls/call_signals.dart';
import '../chat/file_servers.dart';
import '../chat/models.dart';
import '../config.dart';
import '../data_keys/data_events.dart';
import '../data_keys/data_key_list.dart';
import '../data_keys/data_relay_lists.dart';
import '../push/push_registration.dart';

/// NIP-42.
const _relayAuthKind = 22242;

const _encryption = ['nip44_encrypt', 'nip44_decrypt'];

/// What iolite tells the bunker of an identity. The permissions are those that
/// everyday use asks for. The profile, the public lists, the reports and what
/// erases are left out: the bunker asks the user when they come.
final identityClient = _clientWith([
  GiftWrap.kSealEventKind,
  _relayAuthKind,
  kFileAuthorizationKind,
  kDataKeyListKind,
  kPushSubscriptionKind,
  kHttpAuthKind,
  for (final signal in CallSignalKind.values) signal.kind,
]);

/// What iolite tells the bunker of a data key, which deletes what it replaces
/// by itself.
final dataClient = _clientWith([
  kRelayListKind,
  kDataRecordKind,
  kDataStateKind,
  kDeletionKind,
  _relayAuthKind,
  kFileAuthorizationKind,
]);

Nip46ClientMetadata _clientWith(List<int> kinds) => Nip46ClientMetadata(
  name: appName,
  url: appUrl,
  image: '$appUrl/icons/Icon-maskable-192.png',
  perms: [..._encryption, for (final kind in kinds) 'sign_event:$kind'],
);
