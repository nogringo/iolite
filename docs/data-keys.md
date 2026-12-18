# Data keys in iolite

Status: implemented in iolite, except where [Not built yet](#not-built-yet) says otherwise. The kind number of the list is still a placeholder.

iolite is a NIP-17 client that applies [Separation of Identity and Data](https://jumble.social/notes/naddr1qvzqqqr4gupzpv3tq6c9rl2jx2tx4y6y5c6dj4krmse60a0vmjkea5gam3qjpfljq9v8wumn8ghj7un9d3shjtnrd3skgmmwd9sjumn9wshkuur4vgckkee5wdj8v73nds6xvu3e89hry6ny0ge8vercv5ex6urpvdmxzwphdp4kget5wcmnv7thv93hxen3x4kx2ut3w4mn2ar9qythwumn8ghj7un9d3shjtnswf5k6ctv9ehx2ap0qqg8zuj8t9mnwutewfax24t32dh85svadm3). The identity signs and decrypts only what involves other people. Everything the user writes for themselves lives under data keys.

This document fixes three things: the event that lists the data keys, what iolite stores under them, and how each signer type reaches them.

## Who signs what

| Data | Key | Why |
|------|-----|-----|
| Message to a recipient (seal, kind 13) | identity | The recipient must know who wrote it |
| Incoming messages (kind 1059 p-tagged to the identity) | identity | The sender chose that key |
| DM relay list (kind 10050) | identity | Senders read it |
| Data key list | identity | Only the identity may announce or rotate data keys |
| Report of an account (kind 1984) | identity | Relays and other apps weigh a report by who signed it |
| Copy of each sent message | data | Only the user reads it |
| Read markers, drafts, conversation settings | data | Only the user reads them |
| Blocked accounts | data | Only the user reads them |
| Deletion of the user's own data wraps (kind 5) | data | The wrap is p-tagged to the data key |
| NIP-42 auth to read the data | data | No link to the identity on the relay |

The identity is asked for four things only: sealing an outgoing message, opening an incoming one, publishing a list (data keys, DM relays), and signing a report.

## The data key list

A replaceable event signed by the identity, one per identity.

```json
{
  "kind": 10444,
  "pubkey": "<identity pubkey>",
  "tags": [],
  "content": "<NIP-44 ciphertext, encrypted by the identity to itself>"
}
```

The kind number is provisional. It has to be checked against the kinds already in use before anything is published.

The plaintext is a JSON array of tags, as in the private part of a NIP-51 list:

```json
[
  ["key", "<data pubkey>", "dm"],
  ["key", "<data pubkey 2>", "dm"],
  ["key", "<old data pubkey>", "dm", "retiring"],
  ["bunker", "<data pubkey 2>", "<remote signer pubkey>", "wss://relay.one", "wss://relay.two"],
  ["relay", "wss://data.relay.one"],
  ["relay", "wss://data.relay.two"]
]
```

- `key`: a data pubkey, its scope, and an optional status. Without a status, the key is active.
- `bunker`: how to reach a key held by a NIP-46 bunker, namely the remote signer pubkey and its relays. It never holds a secret.
- `relay`: where the data wraps are published and read. Putting the relays here spares a kind 10050 for the data pubkey and a lookup.

The list never holds an nsec. Any app allowed to decrypt with the identity would otherwise get the raw key.

Unknown tags and unknown scopes are kept as they are when a client rewrites the list, so apps do not erase each other's entries.

### Scopes

A scope names what a key covers. iolite reads and writes the scope `dm` and ignores the others. Another app picks its own scope and its own key, so a leak of one key exposes one scope.

### Several active keys

Every active key of a scope receives a copy of each write. A client reads from all of them and merges by rumor id.

- One key: the simple case, and the default.
- Two keys: a lost or overwritten copy survives under the other key, and a divergence is a warning.
- Three keys: the majority settles a divergence.

A `retiring` key is still read but no longer written. It leaves the list once its data has moved.

## What iolite stores under a data key

Everything is a NIP-59 gift wrap (kind 1059) p-tagged to the data key, published to the `relay` entries of the list. Nothing but the p tag and a random pubkey is visible.

The seal (kind 13) is signed by the data key itself and encrypted to itself. The identity takes no part in it.

### Copy of a sent message

NIP-17 has the sender wrap each message a second time for their own identity. iolite wraps that copy for the data keys instead:

- the rumor is the same kind 14 (or 15) that was sent, with the identity as `pubkey` and the same id,
- the seal is signed by the data key,
- one wrap per active `dm` key.

The identity's inbox then holds only what other people sent, and sending a message costs the identity one encryption and one signature per recipient, none for the copy.

### State

State is a kind 30078 rumor (NIP-78), with the data key as `pubkey` and a `d` tag:

| `d` tag | Content |
|---------|---------|
| `iolite:read:<conversation>` | `created_at` of the last message read |
| `iolite:draft:<conversation>` | the unsent text |
| `iolite:conversation:<conversation>` | JSON object of the settings of the conversation. Only `disappearAfter` is written so far, and the entries a client does not know are kept |
| `iolite:settings` | app settings |
| `iolite:blocked` | JSON array of the blocked pubkeys |

`<conversation>` is the sha256 of the sorted participant pubkeys, joined without a separator.

For one `d` tag, the rumor with the latest `created_at` wins. Gift wraps are not replaceable, so after a successful write the client deletes the wraps of the older versions with a kind 5 signed by the data key that targets their wrap ids. NIP-59 asks relays to honor it because the p tag matches the signer.

### Disappearing messages

NIP-17 makes a message disappear with a NIP-40 `expiration` tag on its gift wraps. A conversation has a timer, `disappearAfter` in its settings, in seconds. While it is set, each message the user sends there expires at its `created_at` plus the timer:

- the tag is on the wrap of every recipient and on its seal, in case the seal leaks,
- the copies under the data keys carry the same tag, on the wrap and on the seal, so the sender loses the message when the others do,
- the rumor does not carry it, so its id is the one it would have without a timer.

The timer is state of the data keys: it follows the user to their other devices and the identity signs nothing for it. NIP-17 has no way to tell the others which timer a conversation uses, so the timer covers what the user sends and each member sets their own.

On the way in, a wrap whose `expiration` has passed is not opened, which spares the identity its two decryptions. A message is kept with the earliest expiration of its wrap and its seal. When the time comes the client takes it off the screen and out of its local store, and relays that support NIP-40 drop the wraps on their own.

A message that only names a group is sent without the tag, or the name would go with it. A rotation re-wraps the copies with the expiration they had.

This tidies up, it does not protect: a recipient whose client ignores NIP-40 keeps the message, and so does anyone who copied it.

### Blocking and reporting

Blocking is local and private. The blocked pubkeys are state under the data keys, not a NIP-51 mute list (kind 10000): nobody learns who the user blocked, and the identity signs nothing. A blocked account's messages are still received and kept, since the sender is only known once the wrap is opened. They are hidden: a conversation where everyone else is blocked leaves the list, and a group keeps the messages of its other members. Unblocking shows them again.

Reporting is public. A report is a NIP-56 kind 1984 signed by the identity, with a `p` tag that carries the account and the report type, published to the identity's NIP-65 write relays. It names the account only: the rumor of a message is never published, so a relay has no event to match an `e` tag against.

### Accepting a data wrap

A wrap p-tagged to a data key is accepted only if its seal is signed by one of the user's data keys of that scope, retiring ones included. Anything else is dropped: anyone who learns a data pubkey can send it a wrap.

This differs from the NIP-17 check on purpose. For an incoming message the rumor's pubkey must equal the seal's. For a sent copy the seal is a data key and the rumor's pubkey is the identity: the data key vouches for it.

## Reaching a data key

The identity and the data keys do not need the same signer type. An identity in Amber with a local data key is a valid setup.

| Signer | List entry | On a new device |
|--------|------------|-----------------|
| Local nsec | `key` | The user imports the nsec (or a NIP-49 ncryptsec) from their password manager. It stays in the platform's secure storage. |
| NIP-55 | `key` | The data key is another account in the signer app. `Nip55Signer(publicKey: dataPubkey)` already sends `current_user` on every request. |
| NIP-07 fork | `key` | The extension selects the key from `pubkey` on the event and `current_user` on encryption. |
| NIP-46 | `key` and `bunker` | The app opens a new connection to the bunker with a fresh client key, and the bunker approves it. The `BunkerConnection` stays in secure storage. |

When iolite cannot reach an active key on this device, it says which one and how to add it. It keeps working with the keys it can reach, read-only for the scope if it reaches none.

## Flows

### First launch

1. Log in with the identity.
2. Fetch and decrypt the list: one identity decryption.
3. No list, or no `dm` key: the user picks a signer type, iolite creates or selects the key, then publishes the list. One identity encryption and one signature.
4. From here the data keys work alone.

### Later launches

The decrypted list is cached locally. The identity is asked again only when a newer list event appears.

### Rotation

1. Add the new key as active and mark the old one `retiring`. One identity encryption and one signature.
2. Re-wrap the data for the new key and publish it.
3. Have the old key send a NIP-62 request to vanish to the data relays.
4. Remove the old key from the list.

Rotation protects what comes next. Someone who held the old key keeps what they already downloaded.

### Failed writes

Every wrap goes through a persistent publish queue. A copy that reached key A but not key B is retried, so it is not mistaken for an overwrite.

## Stack

Flutter, on the dostr packages: `dostr_core`, `dostr_nip59`, `dostr_nip46`, `dostr_nip55`, `dostr_nip07`, `dostr_noble`, `dostr_fetchers`, `dostr_url_set` and `dostr_publish_queue`. iolite does not use `dostr_accounts` or `dostr_flutter`: it has its own login and profile widgets.

Local data sits behind one `LocalStore` interface: SQLite (`sqlite3`) on native platforms, IndexedDB on the web. The publish queue is kept there too.

The identity and the data keys are plain `NostrSigner`s, saved to secure storage and restored by the same code. They never mix: the identity is the one signer of the session, and the data keys sit in a separate set that refuses the identity's pubkey. Each is passed as `customSigner` to `GiftWrap` and as `AuthPolicy` to the requests on its relays.

Incoming messages cost the identity two decryptions each. A `CachedNostrSigner` with a persistent `DecryptionCache` makes that a one-time cost per device.

## Open points

1. **Kind number of the list.** 10444 is a placeholder.
2. **NIP-07.** The working tree of dostr already passes `current_user` on encryption and decryption, uncommitted. iolite builds against it. To add a data key, the user switches the extension to the data account and iolite reads its pubkey with `getPublicKey`: whether the fork offers a better way to pick the key still has to be read from its spec.
3. **Default data relays.** Proposal: start from the identity's kind 10050 relays, editable. A relay that filters by pubkey has to accept the data keys.
4. **Default number of keys.** Proposal: one, with duplication as an opt-in setting.
5. **Archiving incoming messages.** Once opened, an incoming message could be re-wrapped for the data key and deleted from the identity's inbox. A new device would then read the whole history with the data key alone. It costs one identity signature per deletion batch and drops the sender's original seal. Not in the first version unless wanted.
6. **Scope of the first version.** Proposal: one-to-one and group text (kind 14), read markers and drafts. Files (kind 15) and reactions later.

## Not built yet

- **Divergence between keys.** Copies under several keys are merged, but two keys that disagree raise no warning and no majority vote.
- **Expired wraps on relays without NIP-40.** A wrap that expired stays on a relay that does not support NIP-40. The data keys could delete their own with a kind 5, as they do for state. Nothing does yet.
- **Files and reactions.** Only kind 14 is read and written.
- **Paging.** Each launch asks the relays for every wrap again, and skips the ones it already opened. There is no `since` and no paging for a long history.
- **Missing DM relays of a recipient.** A message to someone without a kind 10050 waits in the publish queue.
