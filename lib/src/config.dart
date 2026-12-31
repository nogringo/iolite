import 'dart:convert';

import 'package:dostr_core/dostr_core.dart';
import 'package:dostr_nip19/dostr_nip19.dart';

import 'chat/scheduler_client.dart';

const appName = 'iolite';
const appUrl = 'https://iolite.uid.ovh';

/// Shows what a NIP-19 address names, where no app does.
const nostrPages = 'https://njump.me';

/// Those of a new identity, for its profile and its lists, and what is used
/// when an account has no relay list to go by. None keeps the data of the data
/// keys: it would see the identity and the data key side by side.
///
/// Checked on 2026-12-21: both take events from unknown keys.
const fallbackRelays = ['wss://relay.primal.net', 'wss://offchain.pub'];

/// Those of an iolite-server (docs/services.md) to use in place of the one at
/// inbox.iolite.uid.ovh, each for its service. To try one, see the README.
const inboxRelay = String.fromEnvironment('INBOX_RELAY');
const fileServer = String.fromEnvironment('FILE_SERVER');

/// Sends the notifications (Android). There are none when it is empty.
const pushServer = String.fromEnvironment(
  'PUSH_SERVER',
  defaultValue: 'https://inbox.iolite.uid.ovh/push',
);

/// The `nprofile` the server logs at its start: its key is made there.
const _serverScheduler = String.fromEnvironment('SCHEDULER');

/// The relay of iolite-server.
const ioliteRelay = inboxRelay == ''
    ? 'wss://inbox.iolite.uid.ovh'
    : inboxRelay;

/// Where a new identity receives its messages, and what is recommended to the
/// others. The inbox relay forgets them after four weeks: the data keys keep a
/// copy of each one for the next devices.
///
/// Checked on 2026-12-21: both take messages from anyone and show them to their
/// recipient alone.
const defaultMessageRelays = [ioliteRelay, 'wss://relay.nostrcheck.me'];

/// Offered to who wants other ones: all those found on 2026-12-21, among some
/// 2700 relays, that pass the check of those above, one address per server. How
/// long they keep a message is not known. Left out: those where the sender has
/// to authenticate. One where the user keeps the data of the data keys is not
/// offered.
///
/// relay.dreamith.to passed it too, but shows the messages to anyone since
/// 2026-12-30 at the latest. The last four took no step of a call that day.
const otherMessageRelays = [
  'wss://relay.nostr.buzz',
  'wss://relay.hivescope.xyz',
  'wss://relay.formstr.app',
  'wss://relay.layer.systems',
  'wss://relay.anchorman.lol',
  'wss://relay.duck1123.com',
  'wss://wheat.oslim.dev',
  'wss://relay.budabit.club',
  'wss://relay.conduit.market',
  'wss://relay.onosendai.tech',
  'wss://relay.lerants.com',
  'wss://relay.bitblocks.network',
  'wss://relay.psstpsst.chat',
];

/// Proposed to keep the data of the data keys, each run by another team:
/// relay.dreamith.to is by someone who works on Ditto.
///
/// [ioliteRelay] is in [defaultMessageRelays] too, so it sees the identity and
/// the data key together (docs/data-keys.md).
///
/// Checked on 2026-12-21: the last two take the kinds 78 and 30078 of unknown
/// keys and still serve those of 200 days ago. The first takes them once it runs
/// a version of iolite-server newer than 0.2.0. relay.primal.net drops nearly
/// every kind 78 within two months. relay.satlantis.io accepts a NIP-62 request and erases
/// nothing, but takes a NIP-09 deletion. No relay found outside Ditto has NIP-62
/// and is known to keep a kind 78 that long.
const recommendedDataRelays = [
  ioliteRelay,
  'wss://relay.ditto.pub',
  'wss://relay.satlantis.io',
];

/// Where the relay list of each data key is published and looked for, whatever
/// relays it names. The two others of [defaultIndexerRelays] are left out: they
/// have no data, and hear of the identity.
///
/// Checked on 2026-12-31: both take the list of an unknown key, dated two days
/// back, and delete it when asked by id.
const dataKeyHomeRelays = ['wss://relay.ditto.pub', 'wss://relay.satlantis.io'];

/// Offered to who wants other ones: those found on 2026-12-21, among some 1400
/// relays that answered, that pass the check of those above, one address per
/// server. They still serve a kind 78 of 120 days ago, drop what expires, and
/// take a deletion by id and by address: a relay that ignores the second gives a
/// deleted draft back to the next device. One where the user receives messages
/// is not offered.
///
/// private.nmail.li, by the author of iolite, shows an event to its author
/// alone: how long it keeps one cannot be read from outside. It is not in
/// [recommendedDataRelays], since the same person runs the inbox relay of
/// [defaultMessageRelays], which knows the identity.
const otherDataRelays = [
  'wss://private.nmail.li',
  'wss://relay.wavlake.com',
  'wss://relay.dreamith.to',
  'wss://x.kojira.io',
  'wss://relay.nostr.net',
  'wss://nostr.data.haus',
  'wss://freelay.sovbit.host',
  'wss://vault.iris.to',
  'wss://nostr.21crypto.ch',
  'wss://relayone.soundhsa.com',
  'wss://relay.ngengine.org',
  'wss://fanfares.nostr1.com',
  'wss://archive.purplerelay.com',
  'wss://relay.openresist.com',
  'wss://relay.nostu.be',
  'wss://nostr.computingcache.com',
];

/// Where a new identity receives the files sent to it (kind 11708), and what is
/// offered to the others. It serves a file to its recipient alone, and forgets
/// it after four weeks: the device keeps those it opened, with a copy elsewhere
/// for the next ones. That is why it is not in [defaultBlossomServers], which
/// have the picture of the profile.
///
/// Checked on 2026-12-21: it takes an encrypted file from an unknown key.
const defaultInboxServer = fileServer == ''
    ? 'https://inbox.iolite.uid.ovh'
    : fileServer;

/// What a new identity lists as its Blossom servers (kind 10063), and where
/// files go when an account lists none. The copies of the files go there too,
/// then to [otherBlossomServers] when one of them does not take or keep them.
///
/// Checked on 2026-12-21, as [otherBlossomServers]: the first still serves files
/// of 187 days ago, the second of 120. Both took an encrypted file and a picture
/// again on 2026-12-27. blossom.primal.net takes pictures but no encrypted file,
/// as blossom.yakihonne.com does since that day.
const defaultBlossomServers = [
  'https://nostr.download',
  'https://blossom.ditto.pub',
];

/// Offered to who wants other ones: those found on 2026-12-21, among the 825
/// that people list, that take an encrypted file of 25 MB and a picture from
/// unknown keys, give both back unchanged, to a web page too, and delete them.
/// Left out: those that fewer than ten people list, which may not be meant for
/// everyone, and those that lost their old files.
///
/// The first still serves files of 120 days ago. How long the others keep one is
/// not known.
const otherBlossomServers = [
  'https://blossom.dreamith.to',
  'https://blossom.data.haus',
  'https://blssm.us',
];

/// Holds the messages to send later and sends them (kind 5905), on the relay
/// where it takes them, unless the user picks others: the one of iolite-server.
/// What another one already holds goes out from there either way.
final Scheduler proposedScheduler =
    schedulerIn(_serverScheduler) ??
    (
      pubkey:
          '26d995154ffc7f7e655f3f3e686e3d3de10e05d89659d114107d11393aed1950',
      relay: RelayUrl.parse('wss://inbox.iolite.uid.ovh/scheduler'),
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

/// The pubkeys whose message requests come before the others, in hex, one per
/// line (https://github.com/nogringo/nostr-allowlist). None do when it is empty.
const allowlistSource = String.fromEnvironment(
  'ALLOWLIST',
  defaultValue: 'https://raw.githubusercontent.com/nogringo/nostr-allowlist/main/pubkeys.txt',
);

/// Finds people by their name (NIP-50) when the user starts a conversation. It
/// learns the names typed there. None does when it is empty.
///
/// It only has the people of the list above and those they follow
/// (https://github.com/nogringo/agate), so someone it does not find may exist.
const searchRelay = String.fromEnvironment(
  'SEARCH_RELAY',
  defaultValue: 'wss://agate.uid.ovh',
);

/// Describes the latest version of iolite, as GitHub does a release. iolite
/// looks for none when it is empty.
const releaseSource = String.fromEnvironment(
  'RELEASES',
  defaultValue: 'https://api.github.com/repos/nogringo/iolite/releases/latest',
);

/// How someone runs a scheduler of their own.
const schedulerGuide =
    'https://github.com/nogringo/scheduler-dvm#a-dvm-for-yourself';

const nostrConnectRelays = [
  'wss://promenade.fiatjaf.com',
  'wss://relay.ditto.pub',
  'wss://relay.primal.net',
];

/// Where someone without a signer gets one that opens `nostrconnect://` links.
const signerDownload = 'https://github.com/nogringo/peridot#install';

/// How the devices of a call find each other: a list of `RTCIceServer` of
/// WebRTC, in JSON.
const _iceServers = String.fromEnvironment(
  'ICE_SERVERS',
  defaultValue:
      '[{"urls":["stun:stun.cloudflare.com:3478","stun:turn.data.haus:3478"]}]',
);

/// By default, those that tell a device how the outside sees it (STUN) and
/// carry nothing of the call. Those that carry it (TURN) come from the message
/// relays of the user: see `CallRelays`.
///
/// Checked on 2026-12-23: both answer. No TURN server open to everyone was found.
final iceServers = [
  for (final server in jsonDecode(_iceServers) as List)
    (server as Map).cast<String, dynamic>(),
];
