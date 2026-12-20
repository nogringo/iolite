import 'package:dostr_core/dostr_core.dart';
import 'package:dostr_nip19/dostr_nip19.dart';

import 'chat/scheduler_client.dart';

const appName = 'iolite';

/// Those of a new identity, for its lists and its messages, and what is used
/// when an account has no relay list to go by. None keeps the data of the data
/// keys: it would see the identity and the data key side by side.
///
/// Checked on 2026-12-19: relay.primal.net gives few messages older than 30
/// days, nostr.oxtr.dev still gives those of a year ago.
const fallbackRelays = ['wss://relay.primal.net', 'wss://nostr.oxtr.dev'];

/// Those of iolite-server (docs/services.md), all empty until a public build
/// names the one at inbox.iolite.uid.ovh: a list that names the relay or the
/// file server costs each user a signature to change. To try one, see the
/// README.
const inboxRelay = String.fromEnvironment('INBOX_RELAY');
const pushServer = String.fromEnvironment('PUSH_SERVER');
const fileServer = String.fromEnvironment('FILE_SERVER');

/// The `nprofile` the server logs at its start: its key is made there.
const _serverScheduler = String.fromEnvironment('SCHEDULER');

/// Where a new identity receives its messages. The inbox relay forgets them
/// after four weeks: the data keys keep a copy of each one for the next
/// devices.
const defaultMessageRelays = inboxRelay == '' ? fallbackRelays : [inboxRelay];

/// Proposed to keep the data of the data keys. Checked on 2026-12-19: they take
/// the kinds 78 and 30078 of unknown keys and still serve those of 200 days
/// ago. relay.primal.net drops a kind 78 within three weeks.
const recommendedDataRelays = [
  'wss://relay.ditto.pub',
  'wss://relay.dreamith.to',
];

/// Where files go when an account lists no Blossom server (kind 10063).
const defaultBlossomServers = [
  'https://blossom.primal.net',
  'https://nostr.download',
];

/// Holds the messages to send later and sends them (kind 5905), on the relay
/// where it takes them, unless the user picks others: the one of iolite-server,
/// or else the one the author of iolite runs from
/// https://github.com/nogringo/scheduler-dvm. What it already holds goes out
/// from there either way.
final Scheduler proposedScheduler =
    schedulerIn(_serverScheduler) ??
    (
      pubkey:
          '25c75b8453b318c591ac8a09455fcdf96d9582d1636e4c0df87c5d43963f26d4',
      relay: RelayUrl.parse('wss://scheduler.nmail.li'),
    );

/// The scheduler an `nprofile` names, with the first relay it gives.
Scheduler? schedulerIn(String nprofile) =>
    switch (Nprofile.tryDecode(nprofile)) {
      Nprofile(:final pubkey, :final relays) when relays.isNotEmpty => (
        pubkey: pubkey,
        relay: RelayUrl.parse(relays.first),
      ),
      _ => null,
    };

/// How someone runs a scheduler of their own.
const schedulerGuide =
    'https://github.com/nogringo/scheduler-dvm#a-dvm-for-yourself';

const nostrConnectRelays = [
  'wss://promenade.fiatjaf.com',
  'wss://relay.ditto.pub',
  'wss://relay.primal.net',
];
