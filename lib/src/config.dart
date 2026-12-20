const appName = 'iolite';

/// Those of a new identity, for its lists and its messages, and what is used
/// when an account has no relay list to go by. None keeps the data of the data
/// keys: it would see the identity and the data key side by side.
///
/// Checked on 2026-12-19: relay.primal.net gives few messages older than 30
/// days, nostr.oxtr.dev still gives those of a year ago.
const fallbackRelays = ['wss://relay.primal.net', 'wss://nostr.oxtr.dev'];

/// Those of iolite-server (docs/services.md), both empty until its domain is
/// chosen: a list that names the relay costs each user a signature to change.
/// To try a server: `--dart-define=INBOX_RELAY=ws://10.0.2.2:8080` and
/// `--dart-define=PUSH_SERVER=http://10.0.2.2:8080/push`.
const inboxRelay = String.fromEnvironment('INBOX_RELAY');
const pushServer = String.fromEnvironment('PUSH_SERVER');

/// Where a new identity receives its messages. The inbox relay forgets them
/// after four weeks, so another one keeps them for the next devices.
const defaultMessageRelays = inboxRelay == ''
    ? fallbackRelays
    : [inboxRelay, 'wss://nostr.oxtr.dev'];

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
/// where it takes them, unless the user picks others. Run by the author of
/// iolite, from
/// https://github.com/nogringo/scheduler-dvm.
const schedulerPubkey =
    '25c75b8453b318c591ac8a09455fcdf96d9582d1636e4c0df87c5d43963f26d4';
const schedulerRelay = 'wss://scheduler.nmail.li';

/// How someone runs a scheduler of their own.
const schedulerGuide =
    'https://github.com/nogringo/scheduler-dvm#a-dvm-for-yourself';

const nostrConnectRelays = [
  'wss://promenade.fiatjaf.com',
  'wss://relay.ditto.pub',
  'wss://relay.primal.net',
];
