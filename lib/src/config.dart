const appName = 'iolite';

/// Used when an account has no relay list to go by.
const fallbackRelays = ['wss://relay.primal.net', 'wss://relay.ditto.pub'];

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
