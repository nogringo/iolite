# iolite-server

iolite-server is the one server iolite needs. A single program holds an inbox relay, a push server, a scheduler, a file server and a TURN server for calls, behind one domain, with one configuration and one data folder. It carries messages and files from one device to another and forgets them after four weeks. The devices and the data keys keep the history, and the relay is one of those that hold the data of the data keys.

This document fixes what each service accepts, keeps, refuses and learns, and what iolite changes to use them. What a notification looks like is out of its scope.

Status: the server is written, with its five services and its web admin. So is all that iolite changes to use them, below. The server of iolite runs at `inbox.iolite.uid.ovh`. iolite uses them by default: a new identity receives its messages on its relay and its files on its file server, the messages to send later wait on its scheduler, and the notifications of Android and of browsers come from its push server. The TURN server comes after the version 0.5.0. A build may name others: see the [README](../README.md#run) and the [open points](#open-points).

## Principles

1. **Open to every app.** A service never asks which app is calling: iolite is open source and a gift wrap is signed by a throwaway key, so nothing could prove it. It checks what an event is and who it is for.
2. **Standard on the outside.** Other Nostr apps can write to iolite users without knowing this server exists, and iolite works with other relays, push servers, schedulers and file servers.
3. **Replaceable.** Each service can be turned off, and has its own address in the settings of iolite. Nothing in iolite assumes that two of them are the same server.
4. **Easy to host.** One container next to a reverse proxy, one domain to set, and the keys made at the first start.
5. **Data keys on the relay alone.** The push server, the scheduler and the file server never get anything signed by a data key. The relay is among the [data relays](data-keys.md#where-the-data-lives) of a new account, so its operator sees the identity and the data key together. They still cannot read that data. The version 0.2.0 refuses it: the rules below are those of the next one.
6. **No record of addresses.** IP addresses serve the limits below, in memory, and are never written to a log, the one of the reverse proxy included. The only ones on the disk are those the operator blocks.

## Overview

```
 any Nostr app                                                phone of the recipient
      |                                                                 ^
      | kind 1059                                                       | Web Push, encrypted
      v                                                                 |
+---------------------------- iolite-server ---------+      +-----------+----------+
|  inbox relay  ----->  push  -----------------------+----> | push service, then   |
|       ^                                            |      | distributor (ntfy...)|
|       |                                            |      +----------------------+
|  scheduler  ------------------------------------------->  other relays
|                                                    |
|  files                                             |
+----------------------------------------------------+
      ^
      | REQ as the identity, PUT and GET of files, when iolite is open
      |
   iolite
```

| Service | Where it comes from | Work |
|---|---|---|
| Push server | [nostr-push-server](https://github.com/nogringo/nostr-push-server), as a library | split its start from its port |
| Scheduler | [scheduler-dvm](https://github.com/nogringo/scheduler-dvm), as a library | the same, its settings from the configuration, its admin replaced by the one of the server |
| Inbox relay | the relay that scheduler-dvm embeds: `LocalRelay` of nostr-sdk, with LMDB | the rules of an inbox, the retention, NIP-9a |
| File server | new | all of it, for the small part of Blossom iolite needs |
| TURN server | the `turn` crate of [webrtc-rs](https://github.com/webrtc-rs/webrtc), as a library | who may use it, its limits, its listener in TCP |

### One domain

| Address | Service |
|---|---|
| `wss://<host>` and its NIP-11 document | inbox relay |
| `wss://<host>/scheduler` and its NIP-11 document | scheduler |
| `https://<host>/push` | push server: `/push/v1/info`, `/push/v1/subscriptions`, `/push/n/<token>` |
| `https://<host>/upload`, `https://<host>/<sha256>` | file server. BUD-01 wants it at the root of the domain |
| `https://<host>/turn` | credentials for the TURN server |
| `<host>:3478`, in UDP and in TCP | TURN server. It does not go through the reverse proxy |
| `https://<host>/healthz`, `/metrics`, `/admin` | the operator |

The scheduler keeps a relay of its own, on its own path. iolite authenticates as the identity on the inbox relay, and signs each request to the scheduler with a key made for it. On one address, a client would send both over one connection and tie the two together.

### One program

The server is written in Rust, since the two services that exist are. A Docker image that bundles the existing servers would hold strfry in C++, blossom-server on Deno and two programs in Rust, each with its configuration and its way to fail.

- The repository depends on `nostr-push-server` and `scheduler-dvm` at a fixed version. Both stay usable alone, and a fix made in one of them reaches the server by a change of version.
- nostr-sdk is taken from the fork that scheduler-dvm carries, until its changes are released: the rules below need to know who a connection authenticated as.
- nostr-sdk brings the TLS of `ring`, and the push server the one of `aws-lc-rs`. rustls panics at the first connection when a program has both and chose none, so `main` installs one before anything else.

[nostr-relay](https://github.com/nogringo/nostr-relay) and [blossom-inbox-server](https://github.com/nogringo/blossom-inbox-server) are not part of it. They remain the choice for a relay open to every kind of event, and for files kept for long. What is lost: strfry has been proven on large relays, and `LocalRelay` has not. An inbox relay stores little, refuses most events, and answers queries about one recipient, which is far from what strfry was made for.

### What stays inside

When one service calls another at the address of this server, the call does not leave the program:

- the inbox relay gives an event to the push server directly, when the callback of the subscription starts with `https://<host>/push/`,
- the scheduler gives a message to the inbox relay directly, when the relay to publish on is `wss://<host>`,
- the TURN server hands what one of its relays sends to another one directly, when both devices of a call go through it.

The rules and the answers are the same as from outside, except the limit per address, which would count every scheduled message as one sender. Many home networks cannot reach their own public address, and the server has to work there too.

## 1. Inbox relay

It receives gift wraps for the people who chose it, shows each one to its recipient only, and tells their push server. It also keeps the data of apps, such as that of the data keys, and shows it to its author only.

### Who has an inbox

A pubkey has an inbox here when the relay holds a kind 10050 it signed, with a `relay` tag that names this relay. That event is the whole registration: there is no account, no list to manage and nothing specific to iolite. A newer kind 10050 that no longer names the relay, a deletion or a request to vanish ends it. The wraps already there stay until they expire.

### What it accepts

| Kind | Condition |
|---|---|
| 10050 | names this relay, or replaces one that does |
| 1059 | exactly one `p` tag, whose pubkey has an inbox here, and a `created_at` of less than 30 days ago and at most 15 minutes ahead |
| 21059 | as for a kind 1059, with a `created_at` of less than a minute ago |
| 78, 30078 | from any key, of any date in the past: a data key has no kind 10050 |
| 5 | signed by a pubkey that has an inbox here, wraps that did not expire yet, or data. One that names data, in a `k` or an `a` tag, comes from any key: it may arrive before what it deletes |
| 30390 | signed by a pubkey that has an inbox here, names this relay, asks for kind 1059 or 21059, then the checks of NIP-9a |
| 62 | names this relay or all of them, as NIP-62 asks. One that has nothing to delete gets `OK` and is not kept |

Everything else is refused with `blocked:` and a reason. The sender of a wrap does not authenticate, and the relay never asks them to: it would learn who writes to whom.

| Refusal | When |
|---|---|
| `blocked: the recipient has no inbox here` | no kind 10050 of theirs names this relay |
| `blocked: this relay only takes private messages and the data of apps` | another kind |
| `invalid: too old, this relay keeps messages for 30 days` | the wrap would be purged at once |
| `invalid: too old for a call` | the caller gave up since |
| `invalid: dated in the future` | the wrap would stay longer than the others |
| `blocked: the recipient deleted everything up to that date` | a request to vanish is newer than the wrap |
| `rate-limited: slow down` | the limits below. iolite and others try again later |
| `error: this relay is full, try again later` | the messages, or the data, take all the room they may |
| `blocked: not welcome here` | the operator blocked the address, or the author of a list or of data |

Data that its author deleted, and a kind 30078 older than the one that is there, get `OK` with `duplicate:`. They come from a device that did not hear of the change, and iolite would show a refusal as one of the data key.

### Who reads what

| Kind | Served to |
|---|---|
| 10050 | everyone: senders look for it |
| 1059, 21059 | its `p` tag, after NIP-42 |
| 5, 30390, 62, 78, 30078 | its author, after NIP-42. The callback of a 30390 is a secret |

`LocalRelay` lets a rule narrow a filter, not sort the events it finds. So a filter has to keep apart the kinds the table serves to different readers. One that does not is closed with `restricted:` and the reason. A filter without kinds asks for the messages of the reader, and kinds the relay never has are ignored. Live subscriptions, counts and negentropy (NIP-77) follow the same rule.

### Calls

What two devices tell each other to set up a call ([NIP-AC](https://github.com/nostr-protocol/nips/pull/2301)) comes in ephemeral gift wraps, kind 21059. `LocalRelay` gives them to who listens and never hands them to the store, so the server does the rest itself: it calls the push subscriptions, and keeps them in memory for a minute, 32 MB at most. The minute is for a phone that sleeps. The offer of a call is several KB, more than a push may carry, so the phone gets its id and comes for it. Nothing of a call reaches the disk, and a restart forgets it.

### Deletion

The recipient of a wrap deletes it with a kind 5 that names the id of the kind 1059, as NIP-59 gives them the right to. Its sender never can, even with the throwaway key that signed it, and is not told that it happened. For the other kinds, the author deletes, as NIP-09 says.

A request to vanish deletes all that its author signed and all the wraps addressed to them, up to its date. What is newer is accepted: someone who vanished can come back.

The LMDB store of nostr-sdk 0.45 does neither. It refuses the deletion of a wrap by its recipient ([nostr#1442](https://github.com/nostrdevkit/nostr/issues/1442)), refuses for good all that a vanished pubkey signs, and takes again a wrap that a request to vanish deleted. So its own handling of NIP-09 and NIP-62 is turned off, and the server does both in front of the store. A wrap that was deleted does not come back: the server looks for a kind 5 of its recipient that names it, or a request to vanish after its date. The two get different answers:

- After a kind 5, the sender gets `OK` with `duplicate:`, as for a wrap that is still there, and learns nothing.
- After a request to vanish, the wrap is refused. It may be a new message, since a gift wrap is dated up to two days back, and its sender has to know that it did not arrive. So someone who vanishes and comes back misses some messages for two days, and those who wrote them are told.

### Retention

A kind 1059 and a kind 5 are deleted once their `created_at` is 30 days old: four weeks, plus the two days a gift wrap may be dated back. A NIP-40 `expiration` deletes an event earlier. A scheduled message is dated from the time it goes out, so it gets its four weeks too.

The purge runs every hour. The other kinds stay until they are replaced, deleted or expired, the data of apps among them. So does a kind 5 with an `a` tag: without it, anyone who kept a list its author deleted could bring it back. A kind 5 about data stays for the same reason, since data is accepted whatever its date. When it has no `k` tag, it stays as long as its author has data here.

### Push

NIP-9a, with the rules and the figures of nostr-relay:

- The relay sends a challenge to the callback before it accepts a subscription, with 5 seconds to answer.
- It pushes a wrap only to a subscription of its recipient, so the identity signs the subscription, not a throwaway key.
- `filter`, `ignore`, `include_event` and `ignore_self` are followed. With `ignore_self`, a wrap that comes over a connection authenticated as its recipient is not pushed.
- A callback that answers `404` loses its subscription.
- A request fails when it gets another status than `2xx`, or an answer after 5 seconds. After 3 failures in a row, the subscription is suspended for 1 minute, then twice as long each time, up to 1 hour. After a day of failures it is deleted.
- A subscription has 4 requests waiting at most, and a host 100.
- A callback to another server is an `https` address that resolves to public addresses, checked as the push server checks an endpoint, and redirects are not followed.

### Limits

| Limit | Value |
|---|---|
| Size of an event | 96 KB. The largest NIP-44 ciphertext makes a wrap of 88 KB |
| Events per address, or IPv6 /64 network | 10 per second, with bursts of 300: a message to a group is one wrap per member |
| Push subscriptions per pubkey | 20, one per device |
| Challenges in flight | 100, and 4 per address |
| Messages from an address, or IPv6 /64 network | 500 MB a day |
| Messages to a recipient | 200 MB a day |
| All messages together | 24 GB |
| Data from an address, or IPv6 /64 network | 100 MB a day |
| All data together, with its deletions | 20 GB |

The LMDB store holds the messages and the data, and can grow to 64 GB: the rest is what it needs to delete. The two limits are apart, so that data, which stays, never leaves the messages without room. A deletion is taken even when the data has none left, from who has data here.

The bytes are counted as the store takes them, in whole pages of 4 KB. What someone has left comes back little by little, and the count is in memory: a restart forgets it.

### Done when

- A wrap from Amethyst to an iolite user is accepted, and one to a pubkey without an inbox is refused.
- `MessageRelayChecks` of iolite gives the verdict `protects`.
- A wrap disappears after 30 days, after a kind 5 of its recipient, and after a kind 62, and cannot be sent again after the last two.
- A kind 5 signed by the key that signed the wrap leaves it in place.

## 2. Push server

It turns an event of a relay into an encrypted Web Push message for one app on one device, which covers UnifiedPush on Android and browsers, and into a push through Apple (APNs) for iolite on iOS and macOS. It exists: its [README](https://github.com/nogringo/nostr-push-server#readme) describes the API, what the device receives and what a relay is answered. What matters here:

- **No database.** A callback is the push subscription itself, sealed with a key only the server has. A lost key makes every callback answer `404`, and each app subscribes again at its next launch.
- **The callback comes by push, never in the answer to the subscription.** Only the app that reads the messages of an endpoint gets one, and an app that gets it knows that push works on this device. An Apple device is the exception, see below.
- **The event comes with the push when it fits**, up to about 1250 ASCII characters of text. Otherwise the device gets its id and its relay.
- **Floods.** A device gets 20 messages at once, then one every 15 seconds. Beyond that it is told, once a minute at most, to read its relays.
- **What waits is in memory.** A restart loses it, and iolite finds the messages on the relay when it opens.

It serves the relays of others too: an identity that keeps another relay with NIP-9a gives it a callback from here.

Apple only delivers what the holder of the app's key sends, so APNs works for iolite alone, with the key of its Apple developer account in `[push.apns]`. A server without that key still serves Android and browsers.

### Not in the first version

- **FCM**. A distributor that goes through Google gives a Web Push endpoint like the others.

### Done when

- ntfy and Sunup both get a callback, then a message, with iolite closed.
- An iPhone and a Mac show who wrote and what with iolite closed, or that a message came when a bunker holds the key.
- An app that was uninstalled ends with its subscription deleted from the relay, at a push or when it expires.
- 1000 wraps in a minute wake the phone about 25 times, not 1000.

## 3. Scheduler

It holds the messages to send later and sends them, as scheduler-dvm does today: kinds 5905, 7000 and 5, each request encrypted to the key of the scheduler and readable by its author alone.

What changes when it runs inside this server:

- **It is unlisted by default.** It does not announce itself on public relays, nor listen to them for requests. iolite knows its address, and so does anyone its operator gives it to. `announce = true` does both.
- **Its settings come from the configuration file**, with the defaults of scheduler-dvm. Its web admin is off: the one of this server shows its jobs.
- **An address has a limit in bytes**, 100 MB a day, next to the one of events. Each request is signed by a key made for it, so the limits of scheduler-dvm per requester count nothing here.
- **It can still publish through a SOCKS proxy** such as Tor, so that other relays do not see where scheduled messages come from.

The scheduler of today, `wss://scheduler.nmail.li`, keeps running until its last message has gone: a request is tied to the key and the address it was sent to, and can be up to a year away. New requests go to the new one since 2026-12-21, when iolite named it.

### Done when

- A message scheduled through `wss://<host>/scheduler`, for a recipient whose inbox is on the same server, arrives at its time, on a server that cannot reach its own public address.
- The messages scheduled before the change still go out.

## 4. File server

It keeps encrypted files for four weeks after their upload. It speaks Blossom: `PUT` and `HEAD /upload` (BUD-02, BUD-06), `GET` and `HEAD /<sha256>` with range requests (BUD-01), `DELETE /<sha256>` (BUD-12). `/mirror`, `/media`, `/list`, `/pin` and `/report` are off.

### Two ways to read a file

The upload decides who can read it.

| | By link | For its recipients |
|---|---|---|
| Upload | a kind 24242 without a `p` tag | a kind 24242 with the pubkeys that may read it in `p` tags, as in [BUD: Inbox servers](https://openspecs.uid.ovh/spec/npub1kg4sdvz3l4fr99n2jdz2vdxe2mpacva87hkdetv76ywacsfq5leqquw5te/bud-inbox-servers) |
| `GET` and `HEAD` | open to all | needs a `get` token of one of those pubkeys. Anyone else gets the `404` of a file that is not there |
| `DELETE` | the key that uploaded | each pubkey removes the file for itself. It goes when nobody is left |
| For | every app: they download a NIP-17 file from its address alone, without a token | a recipient whose app knows inbox servers |

Both share one storage. A file uploaded in both ways is open to all. An upload gets the same answer whether the file was there or not: the server would otherwise tell anyone who has a file that someone else sent it.

By link, whoever has the address already has the message, and the file is useless without the key the message carries. For its recipients, nobody else can fetch it, and the sender cannot tell whether it was read or deleted. The price: the server learns who the file is for.

### What it accepts

| Rule | Value |
|---|---|
| Type | `application/octet-stream` alone, which is what iolite already sends |
| Size | 100 MB, the limit of iolite, plus the 16 bytes of the encryption tag |
| Content | refused when it starts as a known format, or when its first 512 bytes are all text: an encrypted file looks like noise |
| Authorization | a kind 24242 (BUD-11), from any key, with the hash of the file in an `x` tag and 50 recipients at most |
| Quota per address, or IPv6 /64 network | 1 GB a day, then `429`, which iolite takes as "later" |
| All files together | `max_storage` in the configuration, then `507`, which iolite takes as "later" too |

The check of the content only looks at signatures of 3 bytes or more. With 2 bytes, such as those of BMP, one encrypted file in 65 536 would be refused by chance for each format. A text is only seen as one from 24 bytes, for the same reason. This stops the server from being an image host, not someone who encrypts first: the quota and the four weeks are what makes it useless to them.

Files share their domain with the other services, so a file must never run as a page. Every one is served as `application/octet-stream`, with `nosniff`, as an attachment, and under a `sandbox` content security policy.

### Retention

28 days from the upload, whatever happens next. A download does not extend it. When a file is uploaded again, it is kept 28 days more for those this upload was for, and goes at its time for the others.

### Done when

- iolite sends a file through it, and Amethyst opens it.
- A file uploaded for its recipients is downloaded by each of them, and looks missing to anyone else, its sender's other keys included.
- A PNG sent as `application/octet-stream` is refused.
- A file downloaded every day is gone after 28 days.

## 5. TURN server

It carries the sound and the picture of a call when the two devices do not reach each other: behind two networks that refuse what comes from outside, or through a VPN that carries no UDP, such as Tor. It also lets a user hide their IP address from the person they call. WebRTC encrypts a call from one device to the other, so the server cannot hear it.

### Who may use it

Whoever has an inbox on the relay. One side of a call is enough, the other needs no account here.

1. The NIP-11 document of the relay has a `turn` field, `https://<host>/turn`. It is not part of NIP-11, and another app may read it too.
2. `GET /turn` with a kind 27235 (NIP-98) signed by the identity gives a name and a password, both random, that open relays for 10 minutes. The same ones come back while they have five minutes left. They stay in memory.
3. A call that began goes on after that. Whoever loses their inbox, or gets blocked, opens nothing new.

### Limits

| Limit | Value |
|---|---|
| Relays per person | 24 |
| Carried per person | 10 GB a day, both ways |
| Ports of the relays | 50, from 61000 to 61049, above those Linux takes for itself |
| Connections in TCP | 512, and 32 for one network |
| Where a relay sends | public IPv4 addresses. Not those of the network of the server, nor its own, save for its other relays |

### Choices

- **In the program, not coturn next to it.** One container stays one container, and who may use it follows the inbox at once, without a secret that two programs share.
- **No TLS on its port.** The call is already encrypted, and the name says nothing of the person. TLS would hide from the network that this is a call, which its shape gives away, and would need the certificate that the proxy holds.
- **Off by default**, since it needs ports that the proxy does not open. The Docker Compose file turns it on and publishes them.

### Done when

- Two devices behind networks that both refuse what comes from outside complete a call.
- A phone behind a Tor VPN completes a call.
- With the address hidden, neither the offer nor the candidates hold an address of the device.

## What iolite changes

### For the relay

1. **Two lists for a new identity.** The inbox relay goes first in the kind 10050 and never in the kind 10002, since it takes no profile and no note.
2. **The kind 10050 goes to the relays it names, and there first**, then to the write relays, once the first have it or after five seconds. A sender whose app read the new list before the relay did would be refused for good.
3. **Registration of an existing list.** At launch, iolite sends the kind 10050 it read to the relays it names that do not have it. Someone who added the relay from another app has an inbox once iolite has run.
4. **The check of a relay.** `MessageRelayChecks` writes to a throwaway recipient, whom this relay does not know. When a relay refuses, the throwaway recipient publishes a kind 10050 that names it, with an `expiration` of one hour, then the check goes on. Without this, iolite would tell the user that the relay takes no message. A step of a call then goes to the same recipient, since some relays take the kind 1059 and refuse the kind 21059: iolite says that they take no calls.
5. **An existing identity is offered the relay**, next to those it has. It costs one signature, and nothing changes without the user.

### For push

For each identity, iolite registers one UnifiedPush instance under a random name, so that two identities of a phone have nothing in common for the push server. Once it has the callback, the identity signs:

```json
{
  "kind": 30390,
  "tags": [
    ["d", "<random, one per device and identity>"],
    ["relay", "<one for each message relay that supports NIP-9a>"],
    ["filter", "{\"kinds\":[1059],\"#p\":[\"<identity>\"]}"],
    ["include_event"],
    ["ignore_self"],
    ["callback", "https://<host>/push/n/<token>"],
    ["expiration", "<in 90 days>"]
  ],
  "content": ""
}
```

- One event names all the relays, so a device costs one signature however many there are. Then one every 60 days when iolite is open, and one when the distributor changes the endpoint or when the message relays change. A phone that was lost stops receiving at the expiration.
- Each relay gets the kind 10050 just before the subscription, since this one listens only to who has an inbox.
- The callback comes by push, and a distributor that Android keeps from running in the background may hold it. iolite then keeps the UnifiedPush instance, tells the user to open the distributor, and goes on by itself once the callback is there.
- At launch, at most once a day, iolite checks that the callback still answers a challenge and that the relay still has the subscription.
- Turning notifications off, logging out and deleting the account unregister the UnifiedPush instance. The relay learns it at the next push, so it costs no signature.
- On Android and on an iPhone that holds the key of the identity, the filter also asks for kind 21059, so that a call rings on a phone where iolite is closed. A push about one waits a minute at most for a phone that is away, and says its kind when it holds only an id: iolite then shows nothing for a call that is over. Most steps of a call have nothing to show. A browser shows something for each push, and a Mac could only show a notification, so there iolite does not ask for them: a call rings while iolite runs.
- An event that comes by push takes the same path as one from a relay: it is opened once and stored. When the signer does not answer within 10 seconds, the notification only says that a message came, and the message waits for the next launch.
- When none of the message relays of a user supports NIP-9a, turning notifications on adds this one to their kind 10050, for one more signature, provided its NIP-11 says that it does.
- Where no app of the phone delivers UnifiedPush, iolite stays connected to the message relays by itself, through a foreground service, and this server has no part in it. It asks those relays for the wraps of each identity that wants notifications, in use or not, and what comes takes the path of a push. It costs no signature and works with any message relay, but it uses more battery than a distributor. After a reboot, an update, or a time without network, it asks for what came meanwhile.
- They could also use a bridge such as [npb](https://github.com/coracle-social/npb), with the same push server. Not in the first version.

In a browser, the same steps go through a service worker, [web/push_sw.js](../web/push_sw.js), registered once per identity under `push/<instance>/`, so that two identities of a browser have nothing in common for the push server either:

- The browser asks the user to allow notifications only right after a tap, so iolite asks before it looks at the relays.
- The worker passes each push to the pages of iolite that are open. With none in front, it shows a notification that says only that a message came. A page in the background opens the message and replaces it with who wrote and what, as on Android.
- Safari, and every browser of an iPhone, takes the subscription back after three pushes that show nothing. There the worker shows one for a moment even when iolite is in front, and when the callback comes.
- An iPhone gives push only to iolite added to the home screen. Elsewhere on it, the notifications are not offered. The first screen [offers the home screen](data-keys.md#new-account) instead.

On iOS and macOS, Apple delivers the pushes, to the app iolite ([apple/](../apple/)):

- Apple gives one token to the app, which all its identities share: the push server can tell that two identities are on the same device. Each identity still has its own subscription and callback.
- The callback comes in the answer to the subscription. A silent push would prove that the device gets what is sent to it, but iOS holds those for as long as it wants, or drops them: on a TestFlight build, it did not give the callback in 25 seconds, while Apple had taken it. A device token leads only to Apple and only the app, the push server and Apple know it, so the answer gives little away. The events come as alerts that a notification service extension replaces before they show, iolite running or not. The push server writes `New message` in them, which shows when the extension cannot run.
- The pushes are encrypted for the device, as those of Web Push are (RFC 8291), so Apple does not read which identity they are for. The app makes the keys once, a P-256 key pair and 16 random bytes, gives the push server the public key and those bytes when it subscribes, and keeps them all in a keychain it shares with the extension, readable once the device was unlocked after it started and never in a backup. It keeps them as long as the token, and never subscribes without them. A push that the extension cannot decrypt shows `New message`. One in clear is still read: it comes from a push server older than 0.7.0, or from a subscription made before iolite had these keys, which it makes again at its next launch, for one signature.
- The extension opens the wrap, in Swift (NIP-44 and NIP-59), with the key of the identity. iolite puts only the keys of the identities that it holds and that want notifications in that keychain. The data keys never go there. With a bunker or a signer app, the notification only says that a message came.
- iolite writes in the App Group what the extension needs to word a notification as on Android: the texts in the language of the app, and for each identity the names of its contacts, which conversations are accepted, muted or named, who is blocked, and the message relays. Someone a message mentions goes by the name iolite wrote there, or else by their short npub: the extension asks no relay. A Cashu token or a Lightning invoice shows without its amount. What strangers write is neither named nor quoted.
- A call rings on an iPhone through CallKit. The extension opens the step of the call that a push brings, and drops all but an offer less than 20 seconds old, from someone the user accepted and did not mute. An offer is often too large for a push, which then holds only its id: the extension asks the relay for what it keeps of the calls of that identity, as the identity (NIP-42), and only when the relay is one that the identity lists. It then knows whether the other hung up since, or the user answered elsewhere. iOS starts iolite with the offer (`reportNewIncomingVoIPPushPayload`), which rings and goes on with the call. When CallKit does not take it, a notification says who called.
- What iolite would not show (a message of the user from another device, a reaction, a muted conversation) is hidden: the extension returns an empty notification. Only the `com.apple.developer.usernotifications.filtering` entitlement allows that, and Apple grants it on request, for one team and one App ID. A build signed by another team has to take it out of [apple/NotificationService/](../apple/NotificationService/), and shows `New message` instead.
- Turning notifications off for an identity leaves the token alive, so the push server cannot tell the relays that the device is gone. iolite then asks them to delete the subscription (NIP-09), for one signature, when the identity can sign. It keeps the token even when the last identity leaves: Apple would give another one next time, and keep answering 200 to pushes for this one, so every off and on left one more subscription with the relays.
- On a Mac, iolite also notifies, while it runs, what comes for an identity without push.

On Linux and Windows, iolite has no push. Closing its window leaves it in the tray, where it keeps its relay connections and notifies what comes. The tray starts it at login, without a window, when the user asks. What came while it did not run is not notified.

### For the scheduler

The default scheduler is the one of this server: iolite holds its address and its key, and `SCHEDULER` replaces both with the `nprofile` another server logs at its start. The key is in the backup of the server: a server that lost it would leave each iolite with a scheduler that does not answer. Messages already scheduled stay where they are, and iolite keeps reading both until the last one has gone: each job names the scheduler that holds it. A user who picked the old one next to others keeps it.

### For files

1. **The device keeps the files.** An opened file is stored, as the messages are, and leaves with its message. So is a file the user sends or schedules. A copy goes elsewhere for the next devices, see [For the history](#for-the-history).
2. **One key per file.** On this server, each upload is signed by a key made for it, kept under the data keys with the copy of the message, to delete the file from any device. A data key would be seen from the same address as the identity on the relay. The public servers get that key too, so that they cannot tell that two files come from the same person. The servers of the user's kind 10063 still get the data key, which they may have allowed. A new identity lists the two public ones there, so they get its data key.
3. **Where a file goes.** In this order:
    1. In a conversation between two people, when the recipient has a kind 11708: to the servers it lists, for the recipient and the key made for the file. With that key, the other devices of the sender can read the file too.
    2. Otherwise by link: to the servers of the user's kind 10063 when there are some, or else to this one, when iolite is built with its address, and to the public ones of today when it does not take it. A new identity has a kind 10063, without this server, which would forget its profile picture: what it sends by link does not come here.
4. **A file for a group goes by link.** The token of the upload would list the members of the group to the server. Between two people it names one recipient, as the gift wrap does on the relay.
5. **A new identity lists this server in its kind 11708**, next to its kind 10050. An existing one is offered it on the screen of its keys and relays, where it also takes a server off, or adds another by its address. Both are so since 2026-12-21, without any address to build iolite with.
6. **Reading a file sent to the user's inbox server** needs a token signed by the identity. One token without an `x` tag serves every file of a server for a day, and iolite asks for it when the user opens a file, not before. This adds an entry to the list of what the identity signs in [data-keys.md](data-keys.md#who-signs-what).
7. **Scheduled files go to the public servers of today.** They may leave up to a year later, and this one would have deleted them.
8. **The profile picture stays where it is**, on servers that keep it.

### For calls

1. **It finds the server by the message relays of the user**, in their NIP-11 documents, when a call starts and while the microphone opens. A call waits for it six seconds at most, then goes without.
2. **A setting hides the IP address**, off by default since the call then takes a longer way. WebRTC then only uses the TURN server (`iceTransportPolicy: 'relay'`), and iolite takes any other address out of what it tells. Without a server, there is no call.

### For the history

A new device used to read the messages others sent from the message relays. With four weeks of retention, it would miss the older ones. So iolite copies each message, reaction and deletion it opens under the data keys, as [data-keys.md](data-keys.md#copy-of-a-received-message) describes. It costs the identity nothing: the copy is signed by the data key, and the inbox empties by itself. A new identity then needs no relay that keeps messages for long in its kind 10050. It names this one and `wss://relay.nostrcheck.me`, which also shows each message to its recipient alone, for the days when this one is down. An existing identity keeps the relays it has.

What a device opened before it made copies is copied only when a data key is replaced.

The files follow the same way. Those that a device opened or sent are kept on two Blossom servers, which this one is not, and a new device finds them there: see [data-keys.md](data-keys.md#copies-of-the-files). A file that no device opened within four weeks is lost, and iolite says it in its place.

## What the server learns

| | Sees | Does not see |
|---|---|---|
| Inbox relay | who receives messages, when, their size, the address of the recipient when they read and of whoever sends | who writes, what is said |
| Push server | the endpoint of a device, the wraps it carries and so the identity they are for, the address of the app when it subscribes | who writes, what is said |
| Scheduler | who a scheduled message is for and when it goes out, the address it was sent from | who writes it, what is said |
| File server | the size of a file, the addresses that upload and download it, and its recipient when it was sent to their inbox | what it is, who sent it |
| TURN server | who asks for credentials, the addresses of both ends of a call it carries, when, and how much goes through | what is said or shown |
| Push service and distributor | when the device gets a push, and its size | the identity, any event |
| Apple, on iOS and macOS | when the device gets a push, its size, and the Apple account of the device | the identity, any event |

One program holds all of this, so its operator could match addresses and times: tie an identity to the files it sends, and the sender of a message to its recipient when both use the server. Principles 5 and 6 keep this out of the events and out of the logs. They are a promise of the operator, not a protection. Someone who does not want to rely on it changes the addresses in iolite, or hosts the server: that is what principle 4 is for.

Running the server alone has a price too: what comes from its address is then its owner's. Scheduled messages are the ones to hide, through Tor.

## Running it

### Configuration

One `config.toml`, whose values `IOLITE_SERVER_*` variables override. Only the first two have no default.

```toml
domain = "iolite.example.com"
# Push services write there when something is wrong.
contact = "mailto:you@example.com"

data_dir = "./data"
listen = "127.0.0.1:8080"
# Set when a reverse proxy in front of the server adds X-Forwarded-For.
trust_proxy_headers = false
# Turn it off to try the server on your own machine, without a certificate.
https = true
# Who may open the web admin. Without any, it is not served.
admins = ["npub1..."]

[relay]
enabled = true
retention_days = 30
max_storage = "24 GB"
max_data_storage = "20 GB"

[push]
enabled = true
# Also takes push services in http and on private addresses.
allow_private_endpoints = false

# For iolite on iOS and macOS: the key of its Apple developer account.
# [push.apns]
# team_id = "ABCDE12345"
# key_id = "KEY1234567"
# key_file = "/data/apns.p8"
# topics = ["com.nogringo.iolite"]

[scheduler]
enabled = true
announce = false
# publish_proxy = "socks5://tor:9050"

[files]
enabled = true
max_storage = "50 GB"

[turn]
enabled = false
listen = "0.0.0.0:3478"
ports = "61000-61049"
# The public IPv4 address of the machine. Without it, the one of the domain.
# address = "203.0.113.7"
bytes_per_person = "10 GB"
```

The limits of this document have their keys too, with these values as defaults. The image puts its data in `/data` and listens on every address.

### Data

```
/data
  keys.toml      key of the scheduler, sealing keys and VAPID key of the push server
  relay/         events, in LMDB
  files/         the files, and an SQLite database with their dates and their readers
  scheduler/     state and requests
  blocks.json    the pubkeys and the addresses the operator blocked
```

The first start makes `keys.toml`, with mode 600, and says so in the log with the address of each service. When the data folder holds something and the keys are missing, the server stops instead of making new ones: they would cut every callback and every scheduled message.

`iolite-server backup` writes what is worth keeping to its standard output, while the server runs: the keys, the kinds 10050, 30390 and 62, the messages to send later, and who is blocked. Not the messages that arrived nor the files: a backup would keep them past the four weeks. Nor the data of apps, which is too large for one text: the operator copies the folder of the relay for that, and each user has it on other relays. `iolite-server restore` reads it into an empty data folder. A single stream spares the owners and the modes of files, which get in the way between a container that is not root and its host.

### Deployment

The repository publishes an image to `ghcr.io/nogringo/iolite-server`, for amd64 and arm64, and a Docker Compose file that runs it behind Caddy, which handles TLS. Access logs are off, and Caddy overwrites the header that carries the address of the client. Installing it takes a domain that points to the machine, two values to set, and `docker compose up -d`.

`GET /healthz` answers `200` when every service that is turned on works. `GET /metrics` gives counts for the whole server to a client that sends the bearer token of the configuration, never anything about a pubkey.

The web admin, at `/admin`, shows what the server stores, the push services that fail and the jobs of the scheduler, which it can cancel or send again. It blocks a pubkey, an address or a network. It never shows who a message is for, nor what it says. The operator logs in with a signature (NIP-98) of one of the `admins`, through a browser extension (NIP-07). Nothing blocks the admin itself, so that nobody shuts themselves out.

## Order

1. The repository, with the inbox relay and the push server: enough to try notifications on a phone.
2. In iolite: the relay changes, then push on Android.
3. The scheduler, then iolite moves to it.
4. Files kept on the device, then the file server by link.
5. Files for their recipients, with the kind 11708.
6. Copies of the received messages under the data keys, then the end of the second relay.
7. The web admin.
8. Push on iOS and macOS, through APNs.
9. The TURN server.

Each step is useful without the next.

## Open points

1. **The domain.** `inbox.iolite.uid.ovh`, one name for everything, apart from `iolite.uid.ovh`, where the web app runs. It ends up in the kind 10050 and 11708 of every user, so changing it later means a signature from each of them. Since 2026-12-21, each new identity names it in both. A domain of iolite's own can still take its place at little cost until a public build.
2. **The limits.** The figures of this document are first guesses, to set again with real use.
3. **The size of the scheduler.** One address can schedule 100 MB a day, up to a year ahead, and nothing limits all of them together. The store of scheduler-dvm needs a limit in bytes, as the relay and the files have.
4. **Scheduled files.** With the scheduler and the files in one place, a file could be kept until four weeks after its message goes out. The server would have to learn which file goes with which request.
5. **A device that was off for long.** A push service drops what it kept, 12 hours on ntfy, and iolite then shows nothing until it is opened. A check every few hours by Android's WorkManager would cover it.
6. **The battery of the permanent connection.** What it uses on a phone left still for a night, whether Android cuts it then, and whether iolite has to ask to be left out of the battery optimization, are still to be measured. Each socket sends a ping every 10 seconds while the processor is awake, which could be spaced out.
7. **NIP-9a is a draft** ([nips#2194](https://github.com/nostr-protocol/nips/pull/2194)), and so are inbox servers. Their kinds and their tags may change.
8. **Calls on a closed Mac.** macOS has no CallKit for an extension to ring with, so a call could only show a notification there. Nor does an iPhone ring when a bunker or a signer app holds the key: the extension cannot open the offer.
9. **CallKit in China.** Apple refuses the apps that use it in the App Store of mainland China: iolite would have to leave it out there, or not be offered.
10. **The machine.** The server shares a machine with a mail server: its address, so what the file server and the scheduler do counts for the reputation of the mail, and its disk, which leaves 2 GB for the messages and 4 GB for the files. To settle before a public build.
