# iolite

A NIP-17 client that applies [Separation of Identity and Data](https://jumble.social/notes/naddr1qvzqqqr4gupzpv3tq6c9rl2jx2tx4y6y5c6dj4krmse60a0vmjkea5gam3qjpfljq9v8wumn8ghj7un9d3shjtnrd3skgmmwd9sjumn9wshkuur4vgckkee5wdj8v73nds6xvu3e89hry6ny0ge8vercv5ex6urpvdmxzwphdp4kget5wcmnv7thv93hxen3x4kx2ut3w4mn2ar9qythwumn8ghj7un9d3shjtnswf5k6ctv9ehx2ap0qqg8zuj8t9mnwutewfax24t32dh85svadm3): the identity signs and opens only what involves other people, and data keys keep everything the user writes for themselves.

The web version runs at https://iolite.uid.ovh/. Each push to `main` [builds and deploys it](.github/workflows/pages.yml).

[docs/data-keys.md](docs/data-keys.md) is the protocol: the event that lists the data keys, the relays that hold their data, what is stored under them, and how each signer type reaches them.

## What the identity is asked

- One encryption and one signature per recipient of a message, as much again to take it back, and twice as much to edit it.
- One encryption and one signature per recipient of a reaction, and as much again to take it back.
- As much for a message to send at a later date as for one sent now, when it is scheduled. Nothing when it goes out, nor to cancel it, nor to pick another scheduler.
- Nothing to send again a message that did not reach someone. Only when the publish queue gave up on it more than 30 days ago is it wrapped again, for one encryption and one signature.
- Two decryptions per incoming message, once per device.
- One signature per connection to each relay that asks the identity to authenticate (NIP-42) before it gives its messages: its message relays, and those of its relay list (kind 10002), where other clients may have left them.
- One encryption and one signature when the data key list or the private relay list (NIP-37, kind 10013) changes, and one decryption per device to read the new version.
- One signature to remove for oneself a message someone sent, a whole conversation or all the requests of strangers, for each 400 messages received.
- One signature when the DM relay list (kind 10050) changes.
- Nothing to check a DM relay: throwaway keys send it an empty gift wrap, read it back and try to read it as someone else. Only a relay that refuses that one gets another for the identity, which costs one decryption on each of its other devices that is online within the hour.
- One signature for each device that gets notifications, then one every two months, and one when the message relays or the address the pushes go to change. Nothing to turn them off, save on iOS and macOS while another identity of the device keeps them: one signature then asks the relays to stop.
- One signature when the relay list (kind 10002) changes. What lives on its write relays is copied to the ones it gains as it is, already signed.
- One signature per report of an account (NIP-56), which is public.
- One signature to delete the account from Nostr (NIP-62), and none to delete it from a device.
- One signature when the name or the picture of the profile changes, and one more to upload a new picture.
- One signature when the servers where it puts its own files (kind 10063) change.
- One signature when the servers where it receives files (kind 11708) change.
- One signature a day for each of those servers, the first time the user opens a file sent there. Nothing to open a file sent by link.

The copy of each message and reaction, sent or received, the scheduled messages, the read markers, the drafts, what the user set for each conversation (its timer, and whether it is accepted, pinned, muted or archived) and the blocked accounts are events the data keys sign and encrypt to themselves (NIP-78), on the private relays of the identity. A file is encrypted, then uploaded to Blossom by a key made for it, or by a data key to the servers the identity lists, so it costs the identity no more than a text. The device keeps the files it opened or sent.

## Run

iolite is built on [dostr](https://github.com/nogringo/dostr), taken from pub.dev.

```bash
flutter pub get
flutter run
flutter test
```

A new identity receives its messages on the relay of the [iolite-server](docs/services.md) at `inbox.iolite.uid.ovh`, and on `relay.nostrcheck.me`. That relay of iolite is also the first of its data relays, which takes a version of iolite-server newer than 0.2.0. The files sent to a new identity go to the file server of that iolite-server. The messages to send later go to its scheduler, and the notifications come from its push server. `INBOX_RELAY`, `FILE_SERVER`, `SCHEDULER` and `PUSH_SERVER` take the place of `inbox.iolite.uid.ovh`, each for its service. With `FILE_SERVER`, the files of an account that lists no Blossom server go there first too. An empty `PUSH_SERVER` leaves the notifications out. On Android, those also need an app that delivers [UnifiedPush](https://unifiedpush.org/), such as ntfy or Sunup. In a browser, the browser delivers them, through [web/push_sw.js](web/push_sw.js); on an iPhone, only to iolite added to the home screen. On iOS and macOS, Apple delivers them to the app, and only to the build whose key the push server holds (see [docs/services.md](docs/services.md)). On Linux and Windows, iolite has no push: closing its window leaves it in the tray, where it keeps its relay connections and notifies what comes, and the tray starts it at login when asked. What came while it did not run is not notified. From an emulator, with a server that runs on the same machine:

```bash
flutter run \
  --dart-define=INBOX_RELAY=ws://10.0.2.2:8080 \
  --dart-define=PUSH_SERVER=http://10.0.2.2:8080/push \
  --dart-define=FILE_SERVER=http://10.0.2.2:8080 \
  --dart-define=SCHEDULER=nprofile1...
```

`SCHEDULER` is the `nprofile` the server logs at its start, since its key is made there.

Building for Linux needs GStreamer, which plays the sounds and films the QR codes (`libgstreamer1.0-dev` and `libgstreamer-plugins-base1.0-dev` on Debian), and the X11 and Xi files of the tray (`libx11-dev` and `libxi-dev`). Recording a voice message there needs `parecord`, `pactl` and `ffmpeg` on the machine that runs iolite.

iOS and macOS take the Swift package of [apple/](apple/), which the app and its notification service extension share. Its tests run with `swift test --build-system native` in that folder: the default build system of Xcode 27 does not link them. A build for a device, and any build for macOS, needs a provisioning profile with Push Notifications and App Groups, which Xcode makes once signed in to the team.

The `chat_*_test.dart` files that start from [test/chat_devices.dart](test/chat_devices.dart) run two accounts against a local relay and check where each wrap lands: [chat_service_test.dart](test/chat_service_test.dart) for the messages, [chat_relays_test.dart](test/chat_relays_test.dart), [chat_changes_test.dart](test/chat_changes_test.dart) for what is edited or leaves, and [chat_files_test.dart](test/chat_files_test.dart). They wait less than the app does, see [test/quick_delays.dart](test/quick_delays.dart).

## Layout

- [lib/src/data_keys/](lib/src/data_keys/): the list of data keys, the signers of the keys this device can reach, and how what they sign reaches the private relays.
- [lib/src/self_list.dart](lib/src/self_list.dart): how a list the identity encrypts to itself is fetched and published, for the data keys and for the private relays ([private_relays.dart](lib/src/private_relays.dart)).
- [lib/src/chat/](lib/src/chat/): messages, reactions, files and state (read markers, drafts) on top of NIP-59. [file_servers.dart](lib/src/chat/file_servers.dart) asks a file server what dostr_blossom does not: an upload for its readers alone, and a download with a token. [relay_history.dart](lib/src/chat/relay_history.dart) reads what the relays hold, page after page, and [scheduled.dart](lib/src/chat/scheduled.dart) follows what is to be sent later: [scheduler_client.dart](lib/src/chat/scheduler_client.dart) talks to the scheduler that holds it, and [scheduler_directory.dart](lib/src/chat/scheduler_directory.dart) finds others and tries them.
- [lib/src/media_metadata.dart](lib/src/media_metadata.dart): takes out of a photo or a film what its camera wrote beside it.
- [lib/src/link_previews.dart](lib/src/link_previews.dart): the preview of the first page a message names, which the device reads from the page itself (Open Graph). Its site learns who reads it, as the server of an image does, so it is shown under the same conditions: for the messages of the user and of the conversations they accepted. Only an address of the internet is asked, never one of the device or of its network. Not on the web, where few sites let another page read theirs.
- [lib/src/signers/](lib/src/signers/): how a signer is saved and restored, for the identity and the data keys alike, and the identities a device keeps to move between them.
- [lib/src/storage/](lib/src/storage/): local data, in SQLite on native platforms and IndexedDB on the web.
- [lib/src/services.dart](lib/src/services.dart): what lives as long as the app, and the session of the logged identity. Only one identity has a session at a time.
- [lib/src/server_list_editor.dart](lib/src/server_list_editor.dart): how the identity changes its file servers, those where it receives files (kind 11708) and those where it puts its own (kind 10063).
- [lib/src/vanish.dart](lib/src/vanish.dart): how the relays are asked to forget a key, when the account is deleted or a data key is replaced.
- [lib/src/push/](lib/src/push/): the notifications. [push_subscriptions.dart](lib/src/push/push_subscriptions.dart) has the message relays wake the device, through a distributor on Android ([push_device.dart](lib/src/push/push_device.dart)), the browser ([browser_push_web.dart](lib/src/push/browser_push_web.dart)) or Apple ([apple_push.dart](lib/src/push/apple_push.dart)). [push_delivery.dart](lib/src/push/push_delivery.dart) turns a push into a message, and [message_notifications.dart](lib/src/push/message_notifications.dart) shows it, by way of the system of each platform ([notification_shelf.dart](lib/src/push/notification_shelf.dart)). What strangers write is neither named nor quoted there.
- [lib/src/ui/markdown.dart](lib/src/ui/markdown.dart): how the text of a message reads, with its web addresses, bold, italics, code and lists. Other NIP-17 apps show the marks as they were typed, so iolite draws no more than that, and shows the address of a link whose text says something else.
- [apple/](apple/): what iOS and macOS add. The notification service extension opens what a push brings and words it as [message_notifications.dart](lib/src/push/message_notifications.dart) would, from what iolite writes for it. [apple/Runner/ApplePush.swift](apple/Runner/ApplePush.swift) is the side of the app.
- [lib/src/desktop_tray.dart](lib/src/desktop_tray.dart): the tray of Linux and Windows, where iolite stays once its window is closed. A second launch shows the window of the first.
- [lib/src/links.dart](lib/src/links.dart): the `nostr:` links the system gives iolite on Android, iOS and macOS. Those of a person open the conversation with them.
- [lib/src/ui/](lib/src/ui/): the screens.
- [lib/l10n/](lib/l10n/): the texts of the screens, in English ([app_en.arb](lib/l10n/app_en.arb), the template) and French. `flutter pub get` generates the Dart classes from them.
- [lib/src/language.dart](lib/src/language.dart): the language picked on this device, from the settings, the login screen, or the account menu while the account is being set up. Without one, iolite follows the system. A new `.arb` file is enough to add a language to the choice.
