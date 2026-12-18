const appName = 'iolite';

/// Used when an account has no relay list to go by.
const fallbackRelays = ['wss://relay.primal.net', 'wss://relay.ditto.pub'];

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
