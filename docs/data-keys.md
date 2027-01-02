# Data keys in iolite

Status: implemented in iolite, except where [Not built yet](#not-built-yet) says otherwise. The kind number of the list is still a placeholder.

iolite is a NIP-17 client that applies [Separation of Identity and Data](https://jumble.social/notes/naddr1qvzqqqr4gupzpv3tq6c9rl2jx2tx4y6y5c6dj4krmse60a0vmjkea5gam3qjpfljq9v8wumn8ghj7un9d3shjtnrd3skgmmwd9sjumn9wshkuur4vgckkee5wdj8v73nds6xvu3e89hry6ny0ge8vercv5ex6urpvdmxzwphdp4kget5wcmnv7thv93hxen3x4kx2ut3w4mn2ar9qythwumn8ghj7un9d3shjtnswf5k6ctv9ehx2ap0qqg8zuj8t9mnwutewfax24t32dh85svadm3). The identity signs and decrypts only what involves other people. Everything the user writes for themselves lives under data keys.

This document fixes four things: the event that lists the data keys, the relays that hold their data, what iolite stores under them, and how each signer type reaches them.

## Who signs what

| Data | Key | Why |
|------|-----|-----|
| Message to a recipient (seal, kind 13) | identity | The recipient must know who wrote it |
| Deletion of a sent message, to a recipient (seal, kind 13) | identity | The recipient must know its author asks |
| Reaction to a message, and the request that takes it back, to a recipient (seal, kind 13) | identity | The recipient must know who reacts |
| Incoming messages (kind 1059 p-tagged to the identity) | identity | The sender chose that key |
| Each step of a call, sent (kinds 25050 to 25055) or received (kind 21059) | identity | The other must know who calls, and NIP-AC has it so |
| DM relay list (kind 10050) | identity | Senders read it |
| Deletion of a gift wrap the identity received (kind 5) | identity | NIP-59 gives it to the one the wrap is for |
| Request to the message relays to wake a device (kind 30390) | identity | They give the messages of the identity to nobody else |
| Data key list | identity | Only the identity may announce or rotate data keys |
| Relay list of a data key (kind 10002) | data | It says where that key keeps its data, and costs the identity nothing |
| Report of an account (kind 1984) | identity | Relays and other apps weigh a report by who signed it |
| Profile (kind 0) | identity | Others read it |
| Upload of the profile picture (Blossom authorization, kind 24242) | identity | The profile names the picture, so a data key that uploaded it would be tied to the identity |
| Reading the files sent to the identity's inbox servers (Blossom authorization, kind 24242) | identity | They serve a file to its recipient alone |
| Request to send a message later (kind 5905), and to cancel it (kind 5) | one key per request | The scheduler does not learn who writes, nor that two requests come from the same person |
| Try of a scheduler the user picks | keys thrown away | It is no message of the user |
| Copy of each message and reaction, sent or received, scheduled messages | data | Only the user reads it |
| What the user removed for themselves | data | Only the user reads it |
| Read markers, drafts, conversation settings | data | Only the user reads them |
| Blocked accounts | data | Only the user reads them |
| Where the copies of the files are, and their keys | data | Only the user reads it |
| Deletion of the user's own data (kind 5) | data | It signed the events it deletes |
| Upload and deletion of a file (Blossom authorization, kind 24242) | one key per file, or data for the servers the identity lists | The server does not learn the identity, nor that two files come from the same person |
| NIP-42 auth to read the data | data | No link to the identity on the relay |
| NIP-42 auth to read the gift wraps of the identity | identity | Relays serve them to their recipient alone |
| NIP-42 auth to send a gift wrap | the random key of the wrap | The relay has its pubkey already, and does not learn who writes |
| The same, where the user [identified themselves](#a-relay-that-wants-to-know-who-writes) | identity | That relay only takes messages from people it knows |

The identity is asked for nine things only: sealing an outgoing message, a reaction or the request that takes one of them back, opening an incoming one, deleting it, publishing a list (data keys, relay list, DM relays, inbox servers, file servers), signing a report, rewriting its profile, having its message relays wake a device, reading the files sent to its inbox servers, and authenticating to the relays where the user identified themselves.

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
  ["bunker", "<data pubkey 2>", "<remote signer pubkey>", "wss://relay.one", "wss://relay.two"]
]
```

- `key`: a data pubkey, its scope, and an optional status. Without a status, the key is active.
- `bunker`: how to reach a key held by a NIP-46 bunker, namely the remote signer pubkey and its relays. It never holds a secret.

The list does not say where the data is: see [Where the data lives](#where-the-data-lives). A `relay` tag, which an earlier iolite wrote here, is dropped at the next change.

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

## Where the data lives

Each data key says where it keeps its data as any Nostr author does, with a relay list of its own: a kind 10002 (NIP-65), which it signs.

```json
{
  "kind": 10002,
  "pubkey": "<data pubkey>",
  "tags": [["r", "wss://relay.example.com"]],
  "content": ""
}
```

The identity signs nothing and encrypts nothing for it, and no other app writes to these relays because of it. There is no fallback to a list of the identity.

A device that reads the data key list knows the data keys, and looks for their relay lists at two fixed addresses, their homes: `relay.ditto.pub` and `relay.satlantis.io`. A list goes there whatever relays it names, and to the relays it names. Both take the list of an unknown key and delete it when asked by id, as checked on 2026-12-31. The other indexers are left out: they have no data, and hear of the identity.

A relay that keeps this data has to take events from a key nobody follows, and to keep a kind 78 for good. Many public relays do not: `offchain.pub` drops a kind 78 within a week, `relay.primal.net` nearly all of them within two months (checked on 2026-12-31), and others serve a long history only to the accounts they trust. iolite recommends three: its own, `inbox.iolite.uid.ovh`, then `relay.ditto.pub` and `relay.satlantis.io`. The last two still served kinds 78 and 30078 of more than 200 days on 2026-12-21. They also support NIP-40, which erases the copies that disappear, and take the deletions of a data key (NIP-09).

Each is run by another team, so that the data of a user does not hang on the goodwill of one of them. That has a price: `relay.ditto.pub` supports NIP-62, which a [rotation](#rotation) and the [deletion of the account](#deleting-the-account) rely on, while `relay.satlantis.io` accepts the request and erases nothing: it gets [deletions that name each event](#relays-that-ignore-a-request-to-vanish) instead. Among the 1147 relays whose NIP-11 document was read on 2026-12-21, none outside the team of Ditto has NIP-62 and is known to keep a kind 78 that long.

The relay of iolite is that of [iolite-server](services.md), or the one `INBOX_RELAY` names. It receives the messages of a new account too, so whoever runs it sees the identity and the data key together, and still reads none of the data. It serves an event only to the key that signed it, keeps it until that key deletes it, and supports NIP-40 and NIP-62. The version 0.2.0 of iolite-server refuses the kinds 78 and 30078: iolite then says that this relay refuses the data key, and the data is on the two others.

Whoever wants another one opens a list of relays that passed the same check, but for the age: they still serve a kind 78 of 120 days ago. They also take a deletion by address, without which a deleted draft comes back on the next device. Until the list is opened, none of them hears from the device, and one where the user receives messages is left out. The first of them, `private.nmail.li`, serves an event only to the key that signed it and supports NIP-62. The author of iolite runs it, as well as the relay of iolite.

The list is public: anyone sees that some key uses these relays. It does not name the identity, but the address of a relay of one's own may, and iolite says so where the user first picks the relays, and [asks](#from-the-private-relays-of-the-identity) before it shows one that was encrypted. Its `created_at` is a random time of the last two days, as for [the copies](#what-iolite-stores-under-a-data-key): one signed at the same second as a list of the identity would tell. A relay that is also a message relay (kind 10050) sees the identity and the data key come from the same device, so iolite advises other relays when the user has some. Its own defaults have one in common, the relay of iolite. The best choice is a relay of one's own whose address does not name its owner, or one that serves an event only to the key that signed it.

iolite keeps on the device every event its data keys signed, whichever device signed it, as it was signed. That is what the cases below rely on.

### No list yet

A data key that iolite makes signs its list just before the identity names it, and the list goes out right after. It names the relays of the other data keys, or the three that iolite recommends for a first one. The user changes them later.

A key that the user brings, or that the data key list names already, is looked for first. When both homes answer that it has no list, it takes, in this order, the relays of the other data keys, those of the [private relays of the identity](#from-the-private-relays-of-the-identity), then those this device already used. When none of that says anything, a key that joins the list takes the recommended relays. For one the list named already, the data may be somewhere, so the user is asked before iolite opens, with the same three to take at once or replace by others.

A list is only missing once each home said so. While one of them is silent, it may hold a list that a new one would replace, so iolite publishes none, opens anyway, and says that the copy waits. What the data keys sign stays on the device and goes out once the list is read. iolite does not rewrite a list it could not read.

### From the private relays of the identity

Up to version 0.4.0, iolite kept the data on the relays of the kind 10013 of the identity (NIP-37), and published one when there was none. That list is for the drafts of every app: iolite named there a relay that refuses them, its own, and "Repair" changed it for all of them. Another app could also move the data, and a private relay that knows the identity often refuses a key it does not know.

iolite now reads it once: a data key of the list that has no kind 10002 signs one with the same relays, so the data stays where it is. The identity is asked for one decryption, and for none on a device that read the list before. The kind 10013 is then left as it is, for the other apps, until the account is deleted.

The addresses were encrypted until then, and one may name its owner. The data key signs its list at once when iolite offers all of these relays itself, or when the list of another data key already names them. Otherwise the user is asked first, above the conversations: they make the addresses public, or choose other relays. Until they answer, no list is published and nothing else changes: the data goes to the same relays, which another device finds in the kind 10013. A key that joins or replaces another meanwhile waits for the same answer, and iolite offers no "Repair" of the data relays, since that would publish them.

A device that still has an old version goes on with the kind 10013. The two only part when the relays change.

### The list changes

The change comes from this device or from another one. iolite reads the list again at each launch, and before it rewrites it. While it is open, it listens to the homes for a new version, and follows it at once. It keeps the tags it does not know. The new list also goes to the relays that the old one named.

iolite does the same with the data key list, on the write relays of the identity: following it asks for the decryption that the next launch would have asked for, and a version the identity does not decrypt then waits for that launch.

With several data keys, the data goes to all the relays their lists name together, and a change rewrites the list of each key this device reaches. The list of a key that is only on another device does not count, since it could not be changed here.

At each launch, a home that lost a list gets it again, as it was signed.

A relay that joins the list gets the events this device keeps. They are the same events, with the same ids: no signer is asked, the relays that left are not needed, and two devices that do it write nothing twice. What expired, what was deleted and what belongs to a key that left the data key list is not sent. The copy resumes at the next launch when it was interrupted.

A relay that leaves the list keeps what it has.

### A relay refuses the data key

A relay that filters by pubkey may know the identity and not the data key. iolite never falls back to the identity. The main screen says that the copy of the messages is incomplete, without a word about relays, and offers two ways out. The other relays work meanwhile.

- "Repair" takes the relay off the list and puts a recommended one in its place, for one signature of each data key and none of the identity. The relays that iolite offers behind the recommended ones are tried only when fewer than two would be left, so that they hear nothing from the device before. A relay taken off does not come back until iolite starts again.
- "Details" shows the relay and its answer, whether it refused an event or a subscription. The user copies the npub of the data key to authorize it there and tries again, or takes the relay off the list. The relay then gets everything it refused.

"Repair" only asks again when a new try may be enough: the relay failed this once, or it did not learn who asks and the data key is in a signer, which may not have answered. It is not offered when every data relay refuses: the only copy of some messages may be there, so the user decides.

The message relays (kind 10050) that do not give the identity its messages are repaired the same way. The relay that takes the place first passes the [check of the message relays](../lib/src/message_relay_checks.dart): it gives a message to its recipient and shows it to nobody else.

A relay that does not answer refuses nothing: the publish queue tries again, until the relay [is gone](#a-relay-is-gone).

### A relay loses the data

A relay may lose events after it took them: it purges some kinds, its operator starts again from an empty database, or it limits the size of an account. So iolite asks each data relay, once a week, for up to 50 of the events of the data keys that this device keeps: the 20 oldest, which a purge takes first, and others at random. It asks once the relays gave what they hold, so that what another device replaced or deleted does not seem lost. The events that expire are left out, and so is what the relay has yet to take. The data keys do this: the identity is asked nothing.

A relay that lacks one of them is sent again all this device keeps, as they were signed. Another device may simply not have sent it there yet, so this counts as a loss only for an event the relay took from this device or gave at the last check.

A relay that loses some again after that does not keep the data. iolite treats it as one that refuses: the main screen offers to repair, which replaces it, and the details say that it does not keep the data. It is not sent everything a third time, unless the user tries it again. A relay that does not answer lost nothing: it is asked at the next occasion.

### A relay is gone

A relay may shut down for good, and what is sent to it alone is lost. iolite cannot tell that from an outage, and some relays run at home, so it waits: a relay is gone when it still fails three days after it first did, without an answer in between. One day is enough when no relay of the list answers, since nobody can then write to the user, or the data has no copy elsewhere. The date of the first failure is kept on the device, for each relay.

Only a failure while another relay is connected counts, or a device without a network would find them all gone. A relay of a private network or of Tor never counts, on either side: it may answer another device of the user, and it does not show that this one is online. In a browser, the same goes for a relay without TLS.

iolite treats a relay that is gone as one that refuses for good, among the message relays as among the data relays: the main screen says so, and "Repair" replaces it. When none of the data relays is left, the user decides. A relay that answers again is not gone any more.

## What iolite stores under a data key

A data key signs its own events and encrypts their content to itself with NIP-44. It creates no gift wrap (kind 1059) and reads none: gift wraps are for what the identity exchanges with other people.

The events are those of NIP-78, read with `{"kinds": [78, 30078], "authors": [<data pubkey>]}`:

| Kind | Holds | Content, once decrypted |
|------|-------|-------------------------|
| 78, regular | what is written once: the copy of a message, a reaction or a deletion, and a removal | `{"rumor": <rumor>, "expiration": <seconds>}`, the second entry only when it disappears |
| 78, regular | a message that did not go out yet, see [Scheduled messages](#scheduled-messages) | `{"scheduled": <rumor>, "jobs": [<job>], "expiration": <seconds>}`, the last entry only when it disappears |
| 30078, addressable | what is rewritten: the state | `{"name": <name>, "content": <text>}` |

A gift wrap hides who wrote an event from the relay. Here the writer is the reader, and the `p` tag named the data key anyway. Without the wrap, a relay replaces a state by its next version on its own, a deletion is a plain NIP-09 one, and reading costs the data key one decryption instead of two.

What a relay sees is a pubkey, the number and the size of its events, which are copies and which are states, and when each state changes. Relays that follow NIP-17 serve gift wraps to their recipient only, and nothing asks the same for kinds 78 and 30078, so this is visible to anyone who knows the data pubkey. Nothing in clear may then tie that pubkey to the identity:

- the `d` tag of a state is random and its name is encrypted. The id of a conversation is a hash of pubkeys that anyone can compute,
- the `created_at` of a copy is a random time in the two days before the message, as NIP-59 does. A recipient knows the exact second of a message and would recognize the data key by it,
- the NIP-40 `expiration` tag of a copy is rounded up to the next day (UTC), for the same reason. The exact one is in the content.

### Copy of a sent message

NIP-17 has the sender wrap each message a second time for their own identity. iolite keeps that copy under the data keys instead:

- the rumor is the same kind 14 (or 15) that was sent, with the identity as `pubkey` and the same id,
- it is the content of a kind 78 signed by the data key,
- one event per active `dm` key.

The identity's inbox then holds only what other people sent, and sending a message costs the identity one encryption and one signature per recipient, none for the copy.

### Copy of a received message

The message relays may forget: the inbox relay of iolite-server keeps a message four weeks ([services.md](services.md#1-inbox-relay)). So the data keys also copy what the identity opens, in the same kind 78: the rumor of a message (kind 14 or 15), of a reaction or of a deletion, with the pubkey of whoever wrote it and the expiration of its wrap. A new device then reads the whole history with a data key alone, and the identity is asked nothing more.

The seal of the sender, which proved who wrote the message, is not kept: the data key vouches for it, as it does for the copies of what the user sent.

Each device that opens a message would copy it. So a device copies only once its data relays gave what they hold, then waits up to a minute, and copies only what no other device copied meanwhile. When two devices open a message at once and both copy it, each keeps the copy with the lowest id and deletes the other with a kind 5. A device that opened a message before it made copies does not copy it, but for a [rotation](#rotation), which copies everything it holds.

### State

State is a kind 30078 signed by the data key, under one of these names:

| Name | Content |
|---------|---------|
| `iolite:read:<conversation>` | the time of the last message read, in milliseconds. One in seconds, written by an older version, covers its whole second. What the user saw before they last wrote is read too, whatever the marker says: up to the message theirs follows, or all that goes before it when another client sent it. A scheduled message says nothing of it |
| `iolite:draft:<conversation>` | the unsent text |
| `iolite:reply:<conversation>` | the id of the message that text answers, empty when it answers none |
| `iolite:conversation:<conversation>` | JSON object of the settings of the conversation: `disappearAfter`, a number of seconds; `accepted`, `true` for one the user takes part in (see [Requests](#requests)); `pinned`, `true` for one at the top of the list; `muted`, `true` when its notifications are silent for good, or the time in seconds when they ring again; `archived`, the time of its last message when the user archived it, in milliseconds. An archived conversation is out of the list until a later message comes, unless it is muted: then it stays there whatever comes. The entries a client does not know are kept |
| `iolite:settings` | JSON object of the app settings: `schedulers`, an array with the `pubkey`, the `relay` and the `name` of each one the user picked (see [Scheduled messages](#scheduled-messages)), absent for the one iolite proposes alone. The entries a client does not know are kept |
| `iolite:blocked` | JSON array of the blocked pubkeys |
| `iolite:person:<pubkey>` | JSON object of what the user keeps about someone (see [Names and notes](#names-and-notes)): `name`, the name they gave them, `note`, a text, and `openTo`, an array of the relays that [may learn that the user writes to them](#a-relay-that-wants-to-know-who-writes). Each is absent when there is none. The entries a client does not know are kept |
| `iolite:file:<message>` | JSON object that says where the file of a message has a [copy](#copies-of-the-files): `servers`, an array of Blossom servers; `x`, the sha256 of the encrypted copy; `key` and `nonce`, which decrypt it; `fileKey`, the private key that uploaded it, all four in hex. It is deleted with the message |

`<message>` is the id of its rumor. `<conversation>` is the sha256 of the sorted participant pubkeys, joined without a separator.

For one name, the event with the latest `created_at` wins. Of two with the same `created_at`, the one with the greatest `content` does, compared by UTF-16 code units: each device makes the same choice, whichever it read first and whatever the `d` tags. Relays keep the one with the lowest id instead when both have the same `d` tag (NIP-01), so a client that holds the winner and sees the other writes the winner again with a later `created_at`. The first device that writes a state draws its `d` tag, 16 random bytes in hex, and the others write to the one they read, so each version replaces the one before on the relays. Two devices that write the same state before they see each other give it two `d` tags. The client keeps the version that wins, or the one with the lowest `d` tag when both say the same, and deletes the other with a kind 5 signed by the data key that names its address in an `a` tag. With several active keys, each has its own `d` tag for the state, and the client settles them key by key: it compares what the two addresses hold, not what it already read under another key. Otherwise a device that took the winner from one key would mistake its own older version under the next one for the winner, and delete the right one. A relay deletes only the versions of an address up to the `created_at` of the kind 5 (NIP-09), so the deletion of a state dated ahead of the clock takes the `created_at` of that state.

A read marker only goes forward: the one that covers more wins, whatever its `created_at`, since a device that is still catching up may write an older position later. Relays keep the latest one all the same, so a client that sees the marker that covers less written later, or at the same time, writes the other again with a later `created_at`.

### Deleting and editing a message

The user takes back a message they sent, as NIP-17 describes: a kind 5 rumor with the identity as `pubkey`, an `e` tag with the id of the rumor to delete, a `k` tag with its kind and the `p` tags of the conversation. It is sent like a message, wrapped once per recipient by the identity and copied once per active `dm` key, so the other devices of the user follow it with a data key alone. When the message had an expiration, the wraps and the copies of the deletion have the same one.

A client that receives it removes the message, on one condition: the kind 5 has the `pubkey` of the message it names, which the seal proves. Anyone in a conversation can name any id, so iolite keeps a deletion as the pair of the id and of its author. That pair stays on the device. It holds back a message that comes after its deletion, which happens on a device that reads its relays for the first time, and the deletion of someone else leaves a message alone.

The relays are tidied by the data keys. iolite keeps, for each message the user sent, the id of the event that holds its copy under each data key. On a deletion each of those keys signs a kind 5 that names that event in an `e` tag (NIP-09). A copy that reaches a device after its deletion is deleted the same way. The file of a deleted message leaves its Blossom servers as it does when a message disappears.

Deleting costs the identity what sending cost: one encryption and one signature per recipient. Nothing is asked of it on the way in beyond opening the wrap.

NIP-17 has no event for an edit: the message is deleted and another one takes its place. The user edits a text they sent (kind 14) that way. The new rumor has the tags and the `created_at` of the old one, so it holds the same place in the conversation and keeps the name it gave a group, and another id since its content differs. Its wraps and copies have the expiration the old ones had: an edit does not give a message more time. The events of the new message and of the deletion are all made before any is published, so a signer that refuses midway leaves the message as it was. iolite marks the new version as edited, on both sides, once the deletion that names it in its `edit` tag came. A client that ignores that tag shows the new text without a mark, and one that does not follow the deletion shows both texts. An edit costs the identity two encryptions and two signatures per recipient.

### Removing for oneself

The user removes a message, whoever sent it, or a whole conversation. Nobody is asked for anything and nobody learns it: the others keep what they have. For a message of the user, the same dialog offers to take it back from everyone.

- The gift wraps are deleted from the relays where iolite reads them, those of the kind 10050 and of the kind 10002 of the identity (see [Reading the relays](#reading-the-relays)). NIP-59 gives that right to the one a wrap is for, so the identity signs a kind 5 that names the ids of the wraps in its `e` tags, with a `k` tag of `1059`. The reactions to the message go with it.
- The other devices of the user learn it from the data keys: a kind 5 rumor with the identity as `pubkey` and an `e` tag per message, under a kind 78. It has no `p` tag, which tells it from the deletion of [a message the user takes back](#deleting-and-editing-a-message): it was sent to nobody, and it holds for messages of anyone.

The device keeps the ids it removed, so a relay that still serves a wrap does not bring its message back. A removed message loses its copies under the data keys. The file of a message the user sent stays on its servers, since the others still open it.

A removal names 400 messages at most. A longer conversation takes several, so it costs the identity one signature for 400 wraps. A message the user sent has no wrap of its own to delete: removing it costs the identity nothing, or that one signature when someone reacted to it. A conversation that was removed comes back when someone writes there again.

### Requests

Anyone who knows a pubkey can write to it. A conversation is a request until one of these is true: the user wrote in it, the user accepted it, someone who wrote in it is followed by the identity (kind 3), or someone who wrote in it is a member of a conversation the user takes part in. Requests have their place apart from the other conversations. They are not hidden: a user who has nothing else sees them at once.

Until a request is accepted, iolite loads neither the profile picture of its sender nor the images, custom emojis and link previews of its messages. A stranger chooses the server that holds them, which would learn the IP address of the user and when they look. Their picture stays out of the list of blocked accounts too.

The relays of a stranger could tell them the same. So until then, iolite looks for their name (kind 0) and their message relays (kind 10050) on the indexers alone, and leaves out the write relays of their relay list. When the indexers have no name, their npub shows. When they have no message relays, iolite does not conclude that the stranger has none: it asks their own relays once the request is accepted or answered, and only then [falls back](#someone-without-message-relays) on their relay list.

Accepting writes `accepted` in the settings of the conversation, so it is state of the data keys: the identity signs nothing and the sender is not told. Answering accepts as well, without writing anything. When the last message the user sent there disappears, the setting takes its place.

iolite reads the follow list at each launch and keeps it on the device. It never writes it.

The requests can be removed all at once, as [a conversation is](#removing-for-oneself): one signature of the identity for 400 messages, however many strangers wrote them.

### Replies

A message answers another one of its conversation, as NIP-17 describes: the rumor of the answer, a kind 14 or a kind 15, carries an `e` tag with the id of the rumor it answers. iolite writes `["e", "<id>", "", "reply"]` on both kinds. The relay hint is empty, since the message lives in wraps no relay can be asked for by that id.

Nothing else changes: the same content, the same `p` tags, the same wraps, the same copy under the data keys, so a reply costs the identity what a message costs. When a file and a text are sent together, the file carries the answer.

On the way in, the message answered is the `e` tag marked `reply`, or else the last `e` tag that is not marked `mention` (NIP-10). The client shows it at the top of the answer, with its author and its first words, on two conditions: this device holds it, and it belongs to the same conversation. Anyone can name an id, and a message of another conversation is never quoted. One from a blocked account stays hidden there as everywhere.

A citation is read as well, with or without an `e` tag: a `q` tag, or a NIP-21 address (`nostr:nevent1...`, `nostr:note1...`) in the content, which NIP-17 allows. Flotilla answered that way up to 1.16.0: the address of the message at the top of the content, two line breaks, then the text, with a `q` tag and no `e` tag. Its commit 210536a moves it to the `e` tag. When what is cited is a message of the conversation that this device holds, it shows as the quote of an answer does, and its address leaves the text shown, the preview in the list of conversations included. The address of the message the `e` tag names leaves the text too, held or not. The rumor keeps its content. Any other event that is cited, a public note for instance, shows as a card, and a person goes by their name (see [Links and QR codes](#links-and-qr-codes)). The address of a private message this device does not hold stays in the text as it was written.

iolite does not write a citation. A client that reads the `e` tag and renders the content, as Flotilla does from that commit on, would show the quote twice. The price is on the other side: a Flotilla up to 1.16.0 shows an answer of iolite without its quote.

The answer carries an id, not the text. When the message it answers expires or is taken back, the answer stays and says that the original is unavailable. An edit gives the message another id: iolite follows the `edit` tag of the deletion to the new version, and shows it in the quote. A client that ignores that tag loses the quote of the answers the old text had. The edit of an answer keeps its tags, so it still answers the same message. When the message cited the one it shows with, the user edits the text alone and the address stays at the top of the content.

### Reactions

A reaction is a NIP-25 kind 7, which NIP-17 allows in a conversation. The rumor has the identity as `pubkey`, the emoji as content, an `e` tag with the id of the message and the pubkey of its author, a `k` tag with its kind, and the `p` tags of the other members, the author of the message last as NIP-25 asks. It is sent like a message: wrapped once per recipient by the identity, and copied once per active `dm` key, so the other devices of the user show it with a data key alone.

On the way in, a reaction counts when its `pubkey`, which the seal proves, is a member of the conversation of the message it names: knowing an id is not enough. A member counts once per emoji, and the reactions of a blocked account are hidden with its messages. `+` or an empty content reads as 👍, and `-` as 👎. A reaction may reach a device before its message, which is common on a device that reads its relays for the first time: it is kept, and shows once the message is there.

A custom emoji (NIP-30) is a `:shortcode:` whose image an `emoji` tag gives, in a reaction as in the text of a message. The server of that image learns who reads, as for any image, so it loads under the same conditions: for the messages of the user and of the conversations they accepted, and only over https. Elsewhere the emoji stays as its shortcode. Giving a custom emoji that someone else already gave copies its `emoji` tag, so the others see the image too.

Taking a reaction back is the deletion above: a kind 5 that names the kind 7, wrapped the same way, and followed only when it comes from the author of the reaction. The data keys then delete their copies.

A reaction lives as long as its message. Its wraps carry the expiration of the message, and when the message expires or is taken back, its reactions leave the device with it. In the second case the copies of those the user gave leave the data relays too.

A reaction costs the identity one encryption and one signature per recipient, and as much to take it back. A member gives a message several emojis, each its own kind 7: replacing one by another would cost a deletion more.

### Disappearing messages

NIP-17 makes a message disappear with a NIP-40 `expiration` tag on its gift wraps. A conversation has a timer, `disappearAfter` in its settings, in seconds. While it is set, each message the user sends there expires at its `created_at` plus the timer:

- the tag is on the wrap of every recipient and on its seal, in case the seal leaks,
- the copies under the data keys hold the same time in their content, so the sender loses the message when the others do, and their tag is that time rounded up to the next day,
- the rumor does not carry it, so its id is the one it would have without a timer.

The timer is state of the data keys: it follows the user to their other devices and the identity signs nothing for it. NIP-17 has no way to tell the others which timer a conversation uses, so the timer covers what the user sends and each member sets their own.

On the way in, a wrap whose `expiration` has passed is not opened, which spares the identity its two decryptions. A message is kept with the earliest expiration of its wrap and its seal. When the time comes the client takes it off the screen and out of its local store, and relays that support NIP-40 drop the wraps on their own, and the copies within a day.

A data relay that does not support it gives the copies back when iolite reads it. Their data key then deletes them with a kind 5, once each. It waits for the time of the tag, the end of the day: a deletion at the second the message left would tell the others, who know that second, which data key is the one of the user.

A message that only names a group is sent without the tag, or the name would go with it. A rotation writes the copies again with the expiration they had.

This tidies up, it does not protect: a recipient whose client ignores NIP-40 keeps the message, and so does anyone who copied it.

### Scheduled messages

A text or a file can be sent at a date to come, up to a year ahead, whether the devices of the user are on or not. A [scheduler](https://github.com/nogringo/scheduler-dvm) holds it until then: a service that publishes a signed event at the time it is told (the Scheduler DVM spec, a NIP-90 kind 5905). iolite proposes the one of [iolite-server](services.md#3-scheduler), and the user may [pick others](#picking-schedulers) in Advanced, up to three at once.

The rumor is made when the user schedules it, with the chosen time as its `created_at`, and the identity seals it at once. Each recipient has a gift wrap, and each wrap is a request of its own to each scheduler, with the message relays of that recipient, or [what takes their place](#someone-without-message-relays). The seals and the wraps are dated up to two days before the chosen time, so nothing tells a recipient that the message was scheduled. The timer of the conversation counts from that time too.

Each request is signed by a key made for it alone. The scheduler sees the gift wrap, who it is for, the relays and the time. It learns neither who writes nor what, and nothing in two requests says that they come from the same person, though both reach its relay from the same network address. That is why the requests of a group are not signed by one key, nor by a data key, which the recipients would then point to the identity.

Several schedulers get the same gift wrap, so the message goes out even if one is down at that time. When they all send it, the relays get one event several times and keep it once: the recipient sees one message. The price is that each scheduler learns who it is for and when, and that each has to drop it when the user takes it back.

A scheduler takes all the requests of a message or has none: when it refuses one or does not answer, iolite cancels those it may have. One scheduler is enough for the message to be scheduled, and the user reads which ones did not take it. Once one has it, the others have 3 seconds to answer. When none takes it, the text stays in the field. The answer of a scheduler is the kind 7000 that says `scheduled`, not the `OK` of the relay: a scheduler may read its requests on a relay that is not its own, which keeps them whether it is there or not. Once the message is scheduled, each `dm` key keeps the message in a kind 78, with the date blurred before now rather than before the chosen time, since relays refuse events from the future. Each of its `jobs` has what it takes to follow a request and to cancel it: `id`, `recipient`, `key` (the private key that signed it), `request` (the id of the kind 5905), `scheduler` and `relay`. Any device of the user can then show, change and cancel the message with a data key alone. A client that does not know `scheduled` ignores the event.

Until 2026-12-21, iolite proposed the scheduler at `wss://scheduler.nmail.li`. A message stays with the scheduler that took it, whichever iolite proposes later.

When the time comes, each device shows the message among the others, and the kind 78 becomes its copy: nothing more is written. Each scheduler says in a kind 7000, encrypted to the key of the request, what became of it. A recipient has the message once one scheduler published it. Until then it reads as waiting to be sent, or as not sent when every scheduler failed, and the user can send it again as any other.

A scheduled message is cancelled with a kind 5 signed by the key of each request. Once each scheduler that has it confirms, the data keys write a [removal](#removing-for-oneself) and delete their kind 78. Until then the message reads as being cancelled: a scheduler that is down now could send it when it comes back. A day after the time of the message, iolite no longer waits for them. When one published it meanwhile, it is a sent message like any other and the user reads that it was too late. Changing a message is cancelling it and scheduling another. Deleting its conversation or blocking its recipient cancels it, and so does deleting the account from Nostr. Deleting the account from a device does not.

A note to oneself asks the schedulers nothing: it waits under the data keys, and each device shows it at its time.

A file is encrypted and uploaded when it is scheduled, not when it goes out, since no device may be on then. It goes by link, and not to the file server of iolite-server, which may forget it before. It is not scheduled when no server takes it: unlike a file sent now, it does not wait on the device. Cancelling it, or no scheduler taking it, has the data keys ask the servers to delete the blob. Changing it brings the file back to the composer, so iolite downloads it first. A file with a text under it makes two messages, as when they are sent now, the text one second later.

Scheduling costs the identity what sending costs, one encryption and one signature per recipient, and cancelling costs it nothing.

#### Picking schedulers

The choice is kept under the data keys, so it holds on each device of the user. It goes for the next messages: each `job` names the scheduler that has it, and the ones already scheduled stay where they are, where they can still be cancelled.

iolite lists the schedulers that announce themselves with a kind 31990 that has both `["k", "5905"]` and `["t", "scheduler"]`, read from the indexer relays. Other services use kind 5905 for something else, and the `t` tag tells them apart. The user can also type the npub or the nprofile of one that is not listed. A link opens the [guide to run one's own](https://github.com/nogringo/scheduler-dvm#a-dvm-for-yourself), which works best without an announcement and is then reached by its nprofile.

The spec does not say where a scheduler takes its requests and answers them. iolite looks at its relay list (kind 10002): the relays it both reads and writes first, then the others it reads, after those of the nprofile. It tries four of them at once and keeps the first in that order where the scheduler answers.

A try is a real request, for an empty gift wrap between two keys made for it, due the next day. It is cancelled as soon as the scheduler said `scheduled`, and the wrap expires before it is due in case it is not. A scheduler that does not answer, or refuses, is not picked, and the user reads why. An announcement proves nothing by itself: some stay on the relays long after their service stopped. The one iolite proposes is not tried.

### Files

A file is a NIP-17 kind 15. Its bytes are encrypted with AES-256-GCM under a key and a 12-byte nonce made for that file alone, with the 16 bytes of the tag at the end. The rumor carries the key and the nonce in hex, next to the address of the encrypted blob. NIP-17 does not say how they are written, so on the way in iolite also reads them in base64, with a nonce of any length.

The blob goes to Blossom, never uploaded by the identity: the server gets bytes it cannot read from a pubkey nothing ties to the user, and a file costs the identity what a text costs, one encryption and one signature per recipient. Where it goes, in this order:

1. Between two people, to the inbox servers the recipient lists (kind 11708, [BUD inbox servers](https://openspecs.uid.ovh/spec/npub1kg4sdvz3l4fr99n2jdz2vdxe2mpacva87hkdetv76ywacsfq5leqquw5te/bud-inbox-servers)), three at most. The upload names the recipient and a key made for that file in `p` tags: the server serves the file to them alone.
2. Otherwise, or when none of those takes it, by link: anyone who has the address downloads the encrypted file. To the servers the identity lists in its kind 10063, which the user changes on the screen of the keys and relays, uploaded by the first active `dm` key this device reaches, which they may have allowed. Or else to the file server of [iolite-server](services.md#4-file-server) when iolite is built with its address, then to `nostr.download` and `blossom.ditto.pub` when it does not take it, uploaded by the key made for the file.

Under the servers of that list, iolite offers others, folded as the relays are, so that none hears from the device before the user picks it. They passed a check on 2026-12-21: an encrypted file of 25 MB and a picture, sent by unknown keys, came back unchanged, and were gone once deleted. Many of the servers people list refuse unknown keys or encrypted files: `blossom.primal.net` takes pictures alone, and so does `blossom.yakihonne.com` since 2026-12-27, which was a default server until then. The two default servers passed the same check.

At each launch, iolite asks the servers of the list whether they would take an encrypted file (`HEAD /upload`, BUD-06), without an authorization and without sending one. A server that answers `415`, to that or to a file, takes no encrypted file from anyone: the main screen says that the files may not arrive, and the details name the server. No other answer counts, since it may depend on the key or on the size. "Repair" replaces the server as it does [a relay that refuses](#a-relay-refuses-the-data-key), for one signature of the identity: by a default server, or by one of the others when fewer than two would be left. Each one is first sent a small encrypted file, signed by a key made for that, then asked to delete it. The profile picture stays where it is, and a server that takes a file again is no longer one that refuses.

A file for a group goes by link: the upload would list its members to the server. The address of the first server that takes the blob is the content of the rumor, and the others are `fallback` tags.

The key made for a file is kept on the device and in the copies of its message, as `fileKey` next to `rumor`. Any device of the user deletes the file with it, and reads it from an inbox server of the recipient. The identity reads what was sent to its own inbox servers with a token that names no file: one signature per server and per day, the first time the user opens such a file.

The rumor is sent like a text: wrapped once per recipient by the identity, and copied once per active `dm` key. Another device needs nothing but a data key to open a file the user sent.

An image or a film leaves the device without what its camera wrote beside it, the place it was taken included. The pixels are not touched: JPEG, PNG, WebP, HEIF, AVIF, MP4 and QuickTime files lose those parts alone, but for the side the picture is up on and its colors. A film also loses the tracks that are neither seen, heard nor read, where action cameras and phones write their positions second by second: their samples are zeroed, and the frames stay where they were in the file. An image in another format is drawn again as a PNG. When neither works, iolite says so before the file is sent.

A file weighs 100 MB at most, and 25 MB on the web. Off the web it goes from disk to disk: it is encrypted a piece at a time, with the bytes any AES-GCM would give, and sent from the encrypted copy, so it never is whole in memory. A server that says what it takes (BUD-06) is asked before it is sent the file. When each of them refuses a file of that size, the user reads which ones. Whoever sends or downloads a file sees how far it is, and can stop it: what a server had already taken is then deleted from it.

A file that no server answers for waits on the device, encrypted already, and goes out once one does: iolite tries again by itself, later and later up to every 11 minutes, at each launch, and when a message relay comes back. It waits on this device alone. Only servers that all refuse it stop that, and the user then reads why, and tries again or gives up.

A voice message is a file like any other, in AAC, or in WAV where the device does not write AAC.

On the way in, the blob is read from the address in the rumor, then from its `fallback` addresses, then from the Blossom servers of the sender (BUD-03). An address that serves it to nobody is asked again with a token, when it is one of the user's inbox servers or the file has a key of its own. It has to hash to the `x` tag and to decrypt, or nothing of it is kept. A download that was cut or stopped goes on from where it was, from any of those addresses, until iolite is closed: a server that does not give the end of a file alone sends it whole, and so does one whose end does not match what came before. An image shows itself in a conversation the user wrote in or accepted. Elsewhere it waits to be asked for: downloading it tells its server the address of the reader and the time they read, and anyone can send a message. A sound and a film wait for the user to play them, everywhere.

What a file goes through on its way, in clear or encrypted, is in a folder of the app that other accounts of the device cannot read, and is deleted right after. So is what a player reads: it goes by the extension of a file, so it gets a link to the one that is kept, or a copy on Windows. What a crash left there is deleted at the next launch.

A file that was opened, sent or scheduled stays on the device, decrypted, as its message does, and leaves with it. It is in a folder beside the database, and in the database on the web. Each launch deletes the files there that no message has. A new device downloads it again, from its [copy](#copies-of-the-files) when it has one, and says so when no server has it any more.

When a message that disappears carried a file, the device asks its servers to delete the blob. Only the key that uploaded it can, so the key made for the file tries first, then every `dm` key this device reaches in turn. This tidies up, as the rest does: a server that was not reached keeps a blob whose key went with the message.

### Copies of the files

The inbox server of a recipient forgets a file after four weeks, and a sender may take theirs away. So each file one of the user's devices opened or sent is kept on two Blossom servers for their next devices, as the data keys keep the messages. The identity is asked nothing, neither to make a copy nor to open it.

- **Another file, for who looks from outside.** The copy is encrypted again, under a key and a nonce of its own. The one who sent the file knows its hash, and could otherwise ask the servers whether the user kept it.
- **Two operators.** The servers are those of the kind 10063 of the identity, then the two iolite proposes, then those it offers, which hear nothing from the device unless the first ones are not enough. Two names under one domain count as one operator. The file server of iolite is left out, since it forgets. The file goes up once, and the second server copies it from the first when it can (BUD-04).
- **Who uploads.** A key made for the copy, which the state keeps with the rest, so that any device of the user deletes it. A server that only the user lists gets a data key instead, which they may have allowed.
- **What has none.** A message that disappears, since a device would have to be there to delete the copy. What a stranger sent, until the user accepts the conversation. A file no device opened: it is not downloaded for that alone. And a file the user sent by link to two servers that keep it: these are its copies, until one of them loses it.

As for the [messages](#copy-of-a-received-message), a device waits for what the data relays hold, then up to a minute, so that two of them rarely copy one file. When they do, the latest state wins and the device that wrote the other deletes its copy. What was on a device before iolite made copies is copied too.

Once a week, iolite asks each server for one byte of up to 50 of these files: the 20 oldest, and others at random. It takes a missing one as [a relay that loses the data](#a-relay-loses-the-data): the server is then asked for all of them and gets back what it lost, and one that loses some again is left for another. So is one that has not answered for three days. A device that does not have the file takes it from the other server. A server that refuses a file is not tried again for a week.

The server sees the address of the device, and that a file of some size came from it.

### Names and notes

The user gives someone a name and a note, for themselves alone. Both are state under the data keys, one per person, so that two devices that name two people at once do not undo each other. The identity signs nothing, and neither the relays nor the person learn of it. The pubkey is in the name of the state, which is encrypted.

The name takes the place of the public one wherever iolite names that person: the conversations, the calls and the notifications. The public name stays under the field where the user gives theirs, and a search finds both. The note shows in that dialog alone. The same dialog copies the npub of the person. Each identity of a device has its own names. Blocking someone or deleting their conversation keeps what the user wrote about them.

No other app reads them, since no standard fits. The petname of NIP-02 is public, holds only for the people the user follows, costs the identity a signature each time and has no place for a note. The [contact cards](https://github.com/nostr-protocol/nips/pull/761) are not merged: the private one (kind 31382) derives its `d` tag from the private key, which a remote signer does not do, and the other (kind 30382) says in clear who the contacts are, under a kind that NIP-85 took.

### Blocking and reporting

Blocking is local and private. The blocked pubkeys are state under the data keys, not a NIP-51 mute list (kind 10000): nobody learns who the user blocked, and the identity signs nothing. A blocked account's messages are still received and kept, since the sender is only known once the wrap is opened. They are hidden: a conversation where everyone else is blocked leaves the list, and a group keeps the messages of its other members. Unblocking shows them again.

Whoever blocks or reports an account can also delete the conversation with it, which is not done unless asked. It is the deletion of a conversation and nothing more: the identity signs a kind 5 that names the gift wraps. Only the conversation between the two is deleted, since a group also holds the messages of its other members, and what the account sends later is received and hidden as above.

Reporting is public. A report is a NIP-56 kind 1984 signed by the identity, with a `p` tag that carries the account and the report type, published to the identity's NIP-65 write relays. It names the account only: the rumor of a message is never published, so a relay has no event to match an `e` tag against.

### Profile

The name and the picture are the two things everyone sees, so they are the identity's: it signs the kind 0, published to its NIP-65 write relays and to the indexers where clients look for a profile.

A kind 0 is replaced whole. Before writing, iolite reads the latest one from the relays and keeps everything it does not edit: the other fields of the content and the tags. When no relay answers, it does not write, since a profile rewritten from nothing would lose what it said. The name goes to `display_name` when the profile has one, which is the one shown, and to `name` otherwise. An empty name removes both.

The picture is drawn again before it goes out: the middle of the image, as a square PNG of at most 400 pixels a side. What a camera wrote next to the pixels, the place the photo was taken included, stays on the device. The upload is authorized (kind 24242) by the identity, unlike the file of a message. The blob is public and the profile names its hash, so a data key that uploaded it would be tied to the identity for the server, and the identity keeps the right to delete what it uploaded. The servers are those of a file.

Changing the name costs the identity one signature. A new picture costs one more, for the upload.

The profiles of the people who show stay on the device, and so do their pictures except on the web, where the browser has a cache of its own. The next launch shows both at once, then asks the relays for newer profiles, and shows each version as soon as a relay gives it rather than once the slowest one answered. A picture is asked again of its server after a week, for the launch that follows. Someone who no longer shows leaves after 30 days, with their picture. The identities of the device share these profiles, so deleting an account from the device erases them all.

### Accepting the data of a key

An event is accepted only when one of the user's data keys of that scope signed it, retiring ones included: iolite asks the relays for those authors and for no one else. Knowing a data pubkey lets nobody add anything to it.

A message someone sent must come from the key that sealed it (NIP-17). In a copy, the data key vouches for the rumor, whoever wrote it: the identity, or someone whose message the identity opened.

## Reaching a data key

The identity and the data keys do not need the same signer type. An identity in Amber with a local data key is a valid setup.

| Signer | List entry | On a new device |
|--------|------------|-----------------|
| Local nsec | `key` | The user imports the nsec (or a NIP-49 ncryptsec) from their password manager. It stays in the platform's secure storage. |
| NIP-55 | `key` | The data key is another account in the signer app. `Nip55Signer(publicKey: dataPubkey)` already sends `current_user` on every request. |
| NIP-07 fork | `key` | The extension selects the key from `pubkey` on the event and `current_user` on encryption. |
| NIP-46 | `key` and `bunker` | The app opens a new connection to the bunker with a fresh client key, and the bunker approves it. The `BunkerConnection` stays in secure storage. |

A bunker is told which permissions everyday use takes, so that the user can grant them once, when they connect it. Those of the identity seal and open the messages, log in to the relays and the file servers, set up the calls and the notifications, and keep the two lists of iolite. Those of a data key cover its events (kinds 78 and 30078) and the deletion of what it replaces. The profile, the public lists, the reports, and what the identity erases are not among them: the bunker asks the user when they come. See [client_metadata.dart](../lib/src/signers/client_metadata.dart).

When iolite cannot reach an active key on this device, it says which one and how to add it. It keeps working with the keys it can reach, read-only for the scope if it reaches none.

## Flows

### New account

One tap, for a user who has no Nostr key. Nothing is typed and no relay is waited for.

1. iolite generates two keys, the identity and a data key. Neither is derived from the other.
2. The identity signs its relay list (kind 10002) and its DM relay list (kind 10050), both with the default relays, its Blossom servers (kind 10063), `nostr.download` and `blossom.ditto.pub`, and its inbox servers (kind 11708), `inbox.iolite.uid.ovh`, then the data key list. The data key signs its own relay list (kind 10002), with the recommended data relays. The publish queue sends them.
3. The messages open. The name, the picture and the relays are changed from there. As long as the identity has no name, the empty conversation list and the conversations offer to add one, since the others would only see an npub. In the conversations, the user can decline for good.

The keys are on this device only, and nobody can give them back. From the first message on, the conversation list asks the user to back the account up, until they say they did. Where iolite can notify new messages, it offers that first, and asks for the backup once the user accepted or declined. Logging out before that asks for a confirmation. The reminder is kept on the device. An identity that iolite did not make gets it only for the data key that iolite made for it (see below), and is not told that its account is on this device alone.

Safari, and every browser of an iPhone, erases what a site keeps after seven days of use without a visit ([WebKit](https://webkit.org/tracking-prevention/)), and refuses to store anything for longer (`navigator.storage.persist()`). iolite on the home screen or in the dock is spared. So on an iPhone or an iPad, the first screen offers the home screen, under the button that makes an account and without standing in its way. Someone who makes the account in the browser is told that it may be erased: in the conversation list from the start, and in the conversation an invitation opened, once the name is settled. The home screen has a storage of its own, so the backup dialog shows how to take the account there. In the other browsers, iolite asks for a storage that lasts: when it makes an account in Firefox, which asks the user, and at each launch in the others, which do not.

The backup is one text with the nsec of the identity on its first line, then one line per data key this device holds. Pasted at the login of another device, it gives both, and the data key list says which data keys are in use. When the identity is in a signer, the backup holds the data keys alone, to paste where iolite asks for a data key. The settings keep offering it once it is made. The keys themselves, the relays and the servers are behind "Advanced" there: nobody needs them to send a message.

### First launch of an existing identity

1. Log in with the identity.
2. Fetch and decrypt the list: one identity decryption.
3. No list, or no `dm` key: iolite makes a data key on this device, or takes the ones that came with a pasted backup. It asks nothing when it holds the nsec of the identity and every write relay of the identity answered. Otherwise a screen comes first, with one button, which says that the signer will ask for approvals and names the relays that did not answer. The user may also bring a data key they already have, of any signer type.
4. Fetch the data key list once more. A data key that iolite just made then signs its relay list, with the recommended relays, so the identity is asked for nothing here. One that the user brought keeps the relays its list names. When it has no list, iolite looks for the [private relays of the identity](#from-the-private-relays-of-the-identity): one identity decryption if there are some, which waits for that button, so that the signer asks nothing the user did not start.
5. Publish the data key list: one identity encryption and one signature. A key that iolite made is to be backed up, as for a new account. Logging out asks nothing, since the data keys stay on the device. A key the signer refuses to announce is not kept.
6. No kind 10050: the identity signs one with the default message relays, in the same go, so that others can write to it. See [Where the identity receives its messages](#where-the-identity-receives-its-messages).
7. From here the data keys work alone.

One relay that answers is enough to say that the identity has no list, and an indexer nearly always answers. A list may then be on a write relay that is out of reach, and a new one, which is more recent, would replace it there: the devices that use iolite already would follow it, and the copy under their data keys would be named by nothing. That is why a silent relay brings the screen, and why the list is read again right before it is written. An identity without a relay list (kind 10002) has every relay asked counted instead.

### Where the identity receives its messages

An identity that comes from another app may have no DM relay list (kind 10050). When iolite holds its nsec, it publishes one with the default message relays, at the first launch or at a later one, without a word. With a signer, it does so only as part of the setup, which the user started. At any other time the home screen says that nobody can write to them, and offers it.

- Nothing is published before each write relay of the identity said that it has no such list, or each indexer when the identity has no relay list. While one is silent, the home screen offers it instead, unless the user already chose to set iolite up without the silent ones. Its button reads them all once more, and takes the list it finds.
- A list that names no relay is a choice, and stays until the user presses that button.
- When the relays lost a list this device knows, it goes out again as it was, already signed.
- The list also goes to the indexers when the identity has no relay list, or no sender would find it.

### Later launches

The decrypted data key list and the relay lists of the data keys are cached locally. The identity is asked again only when a newer data key list appears, at launch or while iolite is open.

### Reading the relays

The gift wraps of the identity are read on its message relays (kind 10050) and on every relay of its relay list (kind 10002), read and write alike. NIP-17 has senders write to the first, but other clients also sent there, or to their own relays when the recipient had no kind 10050, and kept the copy of the sender on the relays of its relay list. A user who comes from such a client finds their history there, with a kind 10050 or without one. The relays of the relay list are only read: nothing announces them, what they refuse is not shown, and they do not wake a device. A wrap another client left only on relays of the sender that the user does not list stays out of reach.

Those relays are read the same way, and the data relays too, with the events of each data key. For each relay:

1. A subscription gives what is new. It has no `since`: a wrap is dated up to two days before it is sent, and the copy of a device that was offline may be older.
2. What was already there is read back in time, 500 events at once, each page with the date of the oldest event of the one before as its `until`.
3. Once everything was read, iolite keeps the date. The next launch reads the 30 days before it alone, and a connection that comes back does the same.
4. After 30 days, everything is read once more, for what a device wrote offline longer than that.

A page a relay does not give is asked again later, and the date is not kept until then. What a signer did not open is kept on the device and tried at the next launch.

A subscription that ends because the relay is out of reach opens again, after 2 seconds, then twice as long each time, up to 64. It opens at once when the app comes back in front, where the system may have cut its sockets. The last kind 10050 and kind 10002 of the identity are kept on the device, so a launch without a network knows which relays to listen to. Their lookup goes on until a relay answers.

### Someone without message relays

NIP-17 has senders write to nobody who lacks a kind 10050. iolite departs from it: when relays answered that someone has none, their messages go to the relays their kind 10002 reads. A client that reads the gift wraps there, as iolite does, finds them, even when it is installed later. This holds for a message, a file, a reaction, an edit, a deletion and a scheduled message.

- A kind 10050 is the only place used as soon as there is one. One that names no relay is a refusal: nothing is sent.
- While no relay answers, nothing is concluded, and the message waits.
- The conversation says that they may not see the messages, and that others may see that some arrive: these relays often serve a gift wrap to anyone.
- A call goes to the relays of a kind 10050 alone. Without one, the button is disabled.

Someone without either list cannot be written to, and the conversation says so, with the reason behind Details. The field still takes a draft.

### Proof of work

Some message relays refuse a gift wrap that shows no work (NIP-13), and Flotilla takes a stranger who did less than 16 bits for spam. So iolite gives 16 bits to each wrap it sends, whatever the relay asks: a message, a file, a reaction, an edit, a deletion, a scheduled message, and the empty wrap that checks a relay. A relay that wants more still refuses it.

The random key of the wrap signs once the work is done, so the identity is not asked for anything more. A message that waits since a version of iolite that did no work gets it when it is sent again, in the wrap it already has.

The work takes a fraction of a second on a computer, longer for a long text, and as much again for each member of a group. The message shows once it is done. The steps of a call (kind 21059) do none.

### A message the relays refuse

A message reads as not sent as soon as nothing more is to be expected of the relays of its recipient: at least one refused it, and each of the others refused it too or did not answer three tries in a row, which takes about a minute. The user reads that the servers of this person refuse it, and "Details" shows each relay with its answer. A relay that asks to slow down, or that failed this once, may still take it: the message then waits.

The publish queue goes on asking the relays that did not refuse for good. When one of them takes the message in the end, it reads as sent.

### A relay that wants to know who writes

Some message relays take a gift wrap only from people their user trusts, and read who sends it from NIP-42: [torii](https://github.com/Letdown2491/torii) does in its public mode. iolite authenticates a wrap with its random key, which such a relay does not know, so it refuses the message.

When the answer starts with `restricted:`, `blocked:` or `auth-required:`, or when the relay does not let that key in, the message has a button, "Identify myself". The dialog names the relay and says what it will see: the account of the user, who they write to and when, never what they write. Once the user agrees, the same wrap goes to that relay again, authenticated as the identity. The identity signs the authentication and nothing more.

The choice holds for one relay of one person. It is kept in `openTo`, in [the state about that person](#what-iolite-stores-under-a-data-key), so the user is asked once, on one device. From then on, each wrap for that person (a message, a file, a reaction, an edit, a deletion) goes out twice: authenticated with its random key for all their relays, as before, and as the identity for those of `openTo` that their list still names. The other relays learn nothing, and neither does one that left the list. The publish queue holds the second one under an account of its own, `open:<pubkey>`.

When the relay refuses the identity too, "Details" says that the server knows who writes, and that this person may not accept the messages of the user. iolite does not offer it again.

### A message the relays do not answer to

When none of the relays of a recipient answers three tries in a row, the message still waits, and the user reads that the servers of this person do not answer. "Details" shows them, and says that only this person can change their servers. After 12 tries, which take about an hour, the message reads as not sent, for the same reason. The publish queue then tries every 30 minutes, for 30 days. A try only counts while the device is online.

The queue knows the relays the recipient had when the message left. So as long as one of them does not answer, iolite asks the indexers and the relays of the recipient for their list again: at once, every 30 minutes, at each launch and when the app comes back in front. The message goes to the relays the list has since, in the same gift wrap, and the identity is not asked. Only a message that disappears is left to "Try again" once it reads as not sent, since iolite drops the key of its wrap then.

### Rotation

1. Have the new key sign its relay list, with the relays of the old one. Then add it as active and mark the old one `retiring`. One identity encryption and one signature.
2. Encrypt the data for the new key and publish it.
3. Have the old key send a NIP-62 request to vanish to the data relays, and [deletions](#relays-that-ignore-a-request-to-vanish) to those that ignore it. A home of its relay list that has no data gets a request of its own, which names that list alone.
4. Remove the old key from the list.

Rotation protects what comes next. Someone who held the old key keeps what they already downloaded.

### Deleting the account

The user picks what is deleted.

From this device: iolite closes the session, then deletes the key of the identity and those of the data keys from the secure storage, the local database, the [profiles](#profile) it kept, and what the publish queue still had to send for the account. A bunker is told that its session ends. Nothing is asked of a relay, and the key opens the account again.

From Nostr too, with NIP-62, before the device forgets the keys:

1. The identity signs one request for `ALL_RELAYS`. It goes to its relay list (kind 10002), its message relays (kind 10050), the indexers and the default relays. The relays delete all it ever published, in every app, and the gift wraps addressed to it.
2. If no relay accepts it, nothing else happens and the account stays.
3. The relays that ignore NIP-62 get [deletions](#relays-that-ignore-a-request-to-vanish) from the identity.
4. Each data key this device holds signs its own request, which names the data relays alone, and its own deletions, then the same for the homes of its relay list that have no data. No relay gets an event that names both the identity and a data key.

The messages still held by schedulers are cancelled, with the key of each request. The files of the notes to oneself and the copies of the others are deleted from their servers, by the keys that uploaded them, in 20 seconds at most: nobody else opens them. The files of the other messages stay, since the others still open them.

A relay that did not answer is asked again by the publish queue, after the account is gone from the device. One that only takes authenticated events may refuse it then. The other devices of the user keep the account until it is deleted there, and the recipients keep their messages.

The user then reads how many relays erase everything, how many only delete what iolite knows of, and whether some are asked again.

### Relays that ignore a request to vanish

A relay that does not implement NIP-62 keeps the request like any other event, answers `OK true` and erases nothing. So an `OK` alone does not count as erased: the NIP-11 document of the relay has to list NIP-62. A relay that does not list it, or whose document cannot be read, also gets kind 5 deletions (NIP-09) that name what iolite knows of, up to 400 per event:

- from a data key, every event this device keeps of it, by id, and the states by address too,
- from the identity, its profile, its lists and its reports, by the ids its relays give and by address, and the gift wraps this device received, which NIP-59 lets their recipient delete.

What iolite does not know of stays there: what the identity published in other apps, and what a data key wrote that this device never read. A relay that lists NIP-62 gets no deletion, which would only leave it a list of ids.

### Failed writes

Every event goes through a persistent publish queue. A copy that reached key A but not key B is retried, so it is not mistaken for an overwrite.

## Stack

Flutter, on the dostr packages: `dostr_core`, `dostr_nip59`, `dostr_nip46`, `dostr_nip55`, `dostr_nip07`, `dostr_noble`, `dostr_fetchers`, `dostr_url_set`, `dostr_publish_queue` and `dostr_blossom`. iolite does not use `dostr_accounts` or `dostr_flutter`: it has its own login and profile widgets.

Local data sits behind one `LocalStore` interface: SQLite (`sqlite3`) on native platforms, IndexedDB on the web. The publish queue is kept there too.

The identity and the data keys are plain `NostrSigner`s, saved to secure storage and restored by the same code. They never mix: the identity is the one signer of the session, and the data keys sit in a separate set that refuses the identity's pubkey. The identity seals through `GiftWrap`, a data key signs its events directly, and each is the `AuthPolicy` of the requests on its relays.

Incoming messages cost the identity two decryptions each, once per device: the store keeps the opened rumors and the ids of the wraps they came in. A `CachedNostrSigner` with a persistent `DecryptionCache` does the same for the lists. Messages and state do not go through it, since the cache would keep the text of what was deleted or expired.

The store holds each message twice over: the whole rumor, and a header with its conversation, its author and its dates. All the headers are read at launch, so the list, the unread counts and the order are right at once. The content is read for the 500 latest messages and for the last one of each conversation, then 50 at a time as the user scrolls up. A search, or the quote of an old message, reads further back.

The store is not encrypted. On Android it is left out of the backups and of the copy to a new phone, and on iOS out of the backups, in iCloud or on a computer. The keys are not in it: iOS keeps them in its keychain, which its backups encrypt. An iPhone can read them once the user unlocked it after it started, and not only while it is unlocked, so that a call rings on a locked phone.

On both, the screen is covered as soon as another app takes over, so the app switcher and the picture it keeps show no message. In split screen on Android, the messages stay readable.

### Links and QR codes

The address a user shares, copied or as a QR code, is a page of the web version: `https://iolite.uid.ovh/#npub1...`. Whoever opens it writes to them from there, with nothing to install: the first screen says who invites, and the conversation opens once the account exists. The browser does not send what follows the `#`, so the server of the page does not learn who is written to. The link stays in the address bar until it is opened, for a page that is reloaded or moved to another browser. So does iolite on the home screen of an iPhone, which opens the address it was added with: [manifest-ios.json](../web/manifest-ios.json) has no `start_url`, which would take its place. That address comes back at each launch, so iolite keeps that it opened it. Where iolite is installed, on Android, iOS and macOS, the address opens the app instead, which has the account. That takes a link the user taps: an address typed in a browser, or opened from a page of the same site, stays there, so a `nostr:` link on the first screen still leads to an app the device already has. In a message, iolite opens such an address by itself. The npub and its `nostr:` QR code, for other Nostr apps, are in Advanced.

iolite takes the `nostr:` links (NIP-21) of people, `npub` and `nprofile`, on Android, iOS and macOS. Android only offers it those. The two others give it every `nostr:` link, and it says so for one it cannot open. Before Android 15, the system does not look at what follows a `#`, so a link to the web version that names nobody opens the app too.

The address of a public post in a message, `note`, `nevent` or `naddr`, with or without its `nostr:`, shows as a card that says what the address does: a note, an article, or a post when it is something else or does not tell. iolite does not load the post, since the sender picks the relays the address names, and they would learn when the message is read. The card opens it in the Nostr app of the device, or on [njump.me](https://njump.me) when there is none, whose server then learns which post is read. On iOS, macOS and the web it always opens the page: the first two may give the address back to iolite, and a browser never tells whether an app took it.

The address of a person in a message, `npub` or `nprofile`, with or without its `nostr:`, shows as their name in the sentence, or as their shortened npub while iolite knows none. A tap opens the conversation with them. iolite looks for the name on the indexers alone: the sender picks this person, whose relays would learn when the message is read. An address between marks of code, or that is part of something longer such as `npub1...@npub.cash`, stays as it was written.

A QR code is read on the device by [zxing-cpp](https://github.com/zxing-cpp/zxing-cpp), which is open source and the same on every platform. iolite uses nothing of ML Kit nor of Google Play services, on purpose: ML Kit is proprietary and reports its use to Google. On the web, the reader is served with iolite and not by a CDN, whose script could read the keys the page holds.

The same goes for all that the web version runs: the drawing engine of Flutter, which comes from Google by default, is served with iolite. So are the fonts of the emojis and of the scripts that Roboto lacks, which Flutter also takes from Google by default, whose servers would learn the IP address of the reader and the scripts they read.

## Open points

1. **Kind number of the list.** 10444 is a placeholder.
2. **NIP-07.** To add a data key, the user switches the extension to the data account and iolite reads its pubkey with `getPublicKey`: whether the fork offers a better way to pick the key still has to be read from its spec.
3. **Default number of keys.** Proposal: one, with duplication as an opt-in setting.
4. **Archiving incoming messages.** Done without deleting anything: see [Copy of a received message](#copy-of-a-received-message). The inbox relay of iolite-server forgets on its own.
5. **Scope of the first version.** Proposal: one-to-one and group text (kind 14), read markers and drafts. Files (kind 15) and reactions (kind 7) came next.

## Not built yet

- **Divergence between keys.** Copies under several keys are merged, but two keys that disagree raise no warning and no majority vote.
- **Data written in gift wraps.** iolite first kept everything in gift wraps p-tagged to the data key. It no longer reads them. A device that already opened them still has their data, and writes all of it again as NIP-78 events the first time it knows the data relays. The old wraps stay on their relays, and a rotation asks only the current ones to forget the old key.
- **Relays that left the list.** Nothing erases the data there. A relay that joins gets what this device holds: what only the relays that left have, and no device read, is not copied.
- **Reactions, past the first version.** A reaction does not count as unread and does not move its conversation up the list. One whose message never comes stays in the local store.
- **Deletion and edit, past the first version.** A file is deleted but not edited. When iolite follows the deletion of a sender, it leaves the wrap on the message relays, though the recipient may delete it there as they do for what they remove: that would cost the identity one signature. A wrap that was opened before iolite kept which message each one holds may stay there too when its message is removed. A client that does not read the wrapped kind 5 keeps the message.
- **Copies of the files, past the first version.** Nothing tells the user that a file has fewer than two copies. They are made on any network, mobile data included. A server that is left for another may keep what it had.
- **Files, past the first version.** On the web, a file is held whole in memory. The limits are on what is sent: a download by link has none. A picture is still read whole, on every platform, to take out what its camera wrote, and so is any file saved from an iPhone, since `file_picker` has no other way there. A download that was stopped or cut starts again from its beginning once iolite was closed. The files a device keeps have no limit either, but that of their messages. The recipient of a file sent to their inbox server does not delete it there when they remove its message: it goes after four weeks. A server that only takes the pubkey of the identity refuses the data key. A rotation leaves the blobs under the key that uploaded them, which then no longer deletes them. NIP-17 has no tag for the name of a file, so iolite names the ones it saves. Some drones write their positions in the subtitles of a film, which stay in it. A film in fragments that holds a track of positions cannot be cleaned, and iolite says so before it is sent.
- **Scheduled messages, past the first version.** A server may drop the blob of a file before the message goes out, and nothing checks it. A scheduler that was down when a message was scheduled does not get it later. When no scheduler sends a message, no device of the user does it in their place: the user has to send it again. A recipient who changes their message relays before the time gets the message on the old ones. A member of a group who says nowhere how to reach them is only shown as missed once the message is out. What the scheduler says is kept 30 days: a device that was away longer takes the message as sent.
- **Profile, past the first version.** Only the name and the picture are edited. The user does not choose which part of an image is kept. A picture that was replaced or removed stays on its Blossom servers: deleting it would cost the identity one signature more. An upload that fails is not retried.
- **Requests, past the first version.** Nothing filters spam: each request is a conversation the user reads or deletes, alone or with all the others.
- **Deleting the account, past the first version.** What is on Blossom stays there: the files of the messages, which the others still open, those of the notes to oneself and the copies that a server did not delete in time, and the picture of the profile. A data key that another device holds alone asks nothing. When the relay lists of the data keys could not be read, their data stays. An account the user logged out of keeps its messages and its data keys on the device, until it is opened again and deleted.
- **Links, past the first version.** Windows, Linux and the web do not give iolite the `nostr:` links.
