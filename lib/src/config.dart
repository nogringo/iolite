const appName = 'iolite';

/// Those of a new identity, for its lists and its messages, and what is used
/// when an account has no relay list to go by. None keeps the data of the data
/// keys: it would see the identity and the data key side by side.
///
/// Checked on 2026-12-19: relay.primal.net gives few messages older than 30
/// days, nostr.oxtr.dev still gives those of a year ago.
const fallbackRelays = ['wss://relay.primal.net', 'wss://nostr.oxtr.dev'];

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

const nostrConnectRelays = [
  'wss://promenade.fiatjaf.com',
  'wss://relay.ditto.pub',
  'wss://relay.primal.net',
];
