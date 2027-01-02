# iolite

A NIP-17 client that applies [Separation of Identity and Data](https://jumble.social/notes/naddr1qvzqqqr4gupzpv3tq6c9rl2jx2tx4y6y5c6dj4krmse60a0vmjkea5gam3qjpfljq9v8wumn8ghj7un9d3shjtnrd3skgmmwd9sjumn9wshkuur4vgckkee5wdj8v73nds6xvu3e89hry6ny0ge8vercv5ex6urpvdmxzwphdp4kget5wcmnv7thv93hxen3x4kx2ut3w4mn2ar9qythwumn8ghj7un9d3shjtnswf5k6ctv9ehx2ap0qqg8zuj8t9mnwutewfax24t32dh85svadm3): the identity signs and opens only what involves other people, and data keys keep everything the user writes for themselves.

The web version runs at https://iolite.uid.ovh/. Each push to `main` that passes [the tests](.github/workflows/test.yml) [builds and deploys it](.github/workflows/pages.yml).

[docs/data-keys.md](docs/data-keys.md) is the protocol: the event that lists the data keys, the relays that hold their data, what is stored under them, and how each signer type reaches them.

## Install

The [latest release](https://github.com/nogringo/iolite/releases/latest) has the packages for Android, Linux, macOS and Windows, and says which file is for which system. On an iPhone or an iPad, add https://iolite.uid.ovh/ to the home screen. iolite then says when a newer version is out (see [New versions](#new-versions)).

## What the identity is asked

- One encryption and one signature per recipient of a message, as much again to take it back, and twice as much to edit it.
- As much again for each file: each one is a message of its own, and so is the text under them. Ten files, the most iolite sends at once, cost ten encryptions and ten signatures per recipient.
- One encryption and one signature per recipient of a reaction, and as much again to take it back.
- As much for a message to send at a later date as for one sent now, when it is scheduled. Nothing when it goes out, nor to cancel it, nor to pick another scheduler.
- Nothing to send again a message that did not reach someone. Only when the publish queue gave up on it more than 30 days ago is it wrapped again, for one encryption and one signature.
- Two decryptions per incoming message, once per device.
- One signature per step of a call sent, and one decryption per step received. To call someone and hang up costs two signatures and one decryption, and to answer costs two signatures, the second one for the other devices of the user, which then stop ringing. Each side signs once more when one of its message relays has a server that carries calls, and not again for the calls of the next minutes. Turning the camera on during a voice call costs one more, and so does each way to reach the device that was found late: iolite waits up to a second to put them all in the first step. The sound and the picture go from one device to the other and cost nothing.
- One signature per connection to each relay that asks the identity to authenticate (NIP-42) before it gives its messages: its message relays, and those of its relay list (kind 10002), where other clients may have left them.
- One signature per connection to a relay that only takes messages from people it knows, once the user agreed to identify themselves there. Nothing otherwise: a relay that wants the sender to authenticate gets the random key of the gift wrap, and does not learn who writes.
- One encryption and one signature when the data key list changes, and one decryption per device to read the new version.
- Nothing when the relays of the data change: each data key signs a relay list of its own (NIP-65, kind 10002). An account that used iolite 0.4.0 or older is asked for one decryption at most, to find the relays it had (NIP-37, kind 10013). Their addresses were encrypted: when iolite does not offer one of them itself, the user is asked before the data key publishes it.
- One signature to remove for oneself a message someone sent, a whole conversation or all the requests of strangers, for each 400 messages received. Nothing to remove for oneself one the user sent, unless someone reacted to it: one signature then.
- One signature when the DM relay list (kind 10050) changes, or when iolite is set up for an identity that has none.
- Nothing to check a DM relay: throwaway keys send it an empty gift wrap, read it back and try to read it as someone else. Only a relay that refuses that one gets another for the identity, which costs one decryption on each of its other devices that is online within the hour.
- One signature for each device that gets notifications, one more when no message relay of the user can wake it, since iolite then adds its own to them, then one every two months, and one when the message relays or the address the pushes go to change. Nothing to turn them off, save on iOS and macOS while another identity of the device keeps them: one signature then asks the relays to stop.
- One signature when the relay list (kind 10002) changes. What lives on its write relays is copied to the ones it gains as it is, already signed.
- One signature per report of an account (NIP-56), which is public.
- One signature to delete the account from Nostr (NIP-62), and none to delete it from a device.
- One signature when the name or the picture of the profile changes, and one more to upload a new picture.
- One signature when the servers where it puts its own files (kind 10063) change.
- One signature when the servers where it receives files (kind 11708) change.
- One signature a day for each of those servers, the first time the user opens a file sent there. Nothing to open a file sent by link, nor to keep a copy of the files for the next devices of the user.

The copy of each message and reaction, sent or received, the scheduled messages, the read markers, the drafts, what the user set for each conversation (its timer, and whether it is accepted, pinned, muted or archived), the names and the notes the user gives people and the blocked accounts are events the data keys sign and encrypt to themselves (NIP-78), on the relays that each data key lists. A file is encrypted, then uploaded to Blossom by a key made for it, or by a data key to the servers the identity lists, so it costs the identity no more than a text. The device keeps the files it opened or sent, and has two servers keep a copy of each for the next devices (see [docs/data-keys.md](docs/data-keys.md#copies-of-the-files)).

## Run

iolite is built on [dostr](https://github.com/nogringo/dostr), taken from pub.dev.

```bash
flutter pub get
flutter run
flutter test
```

A new identity receives its messages on the relay of the [iolite-server](docs/services.md) at `inbox.iolite.uid.ovh`, and on `relay.nostrcheck.me`. That relay of iolite is also the first of its data relays, which takes a version of iolite-server newer than 0.2.0. The files sent to a new identity go to the file server of that iolite-server. The messages to send later go to its scheduler, and the notifications come from its push server. `INBOX_RELAY`, `FILE_SERVER`, `SCHEDULER` and `PUSH_SERVER` take the place of `inbox.iolite.uid.ovh`, each for its service. With `FILE_SERVER`, the files of an account that lists no Blossom server go there first too. An empty `PUSH_SERVER` leaves the notifications out. `ICE_SERVERS` takes the place of the servers that help the devices of a call find each other (see [Calls](#calls)). On Android, an app that delivers [UnifiedPush](https://unifiedpush.org/), such as ntfy or Sunup, receives those. Without one, iolite stays connected to the message relays by itself, which uses more battery and shows a permanent notification. In a browser, the browser delivers them, through [web/push_sw.js](web/push_sw.js); on an iPhone, only to iolite added to the home screen. On iOS and macOS, Apple delivers them to the app, and only to the build whose key the push server holds (see [docs/services.md](docs/services.md)). On Linux and Windows, iolite has no push: closing its window leaves it in the tray, where it keeps its relay connections and notifies what comes, and the tray starts it at login when asked. What came while it did not run is not notified. From an emulator, with a server that runs on the same machine:

```bash
flutter run \
  --dart-define=INBOX_RELAY=ws://10.0.2.2:8080 \
  --dart-define=PUSH_SERVER=http://10.0.2.2:8080/push \
  --dart-define=FILE_SERVER=http://10.0.2.2:8080 \
  --dart-define=SCHEDULER=nprofile1...
```

`SCHEDULER` is the `nprofile` the server logs at its start, since its key is made there.

In a browser, the emojis and the scripts that Roboto lacks need fonts that iolite serves itself instead of taking them from Google. [tool/fetch_fallback_fonts.sh](tool/fetch_fallback_fonts.sh) downloads them, once per version of Flutter. Flutter still takes its drawing engine from Google unless told otherwise:

```bash
tool/fetch_fallback_fonts.sh
flutter run -d chrome --no-web-resources-cdn
```

Building for Linux needs GStreamer, which plays the sounds and films the QR codes (`libgstreamer1.0-dev` and `libgstreamer-plugins-base1.0-dev` on Debian), libmpv, which plays the films (`libmpv-dev`), and the X11 and Xi files of the tray (`libx11-dev` and `libxi-dev`). iolite does not start on a machine without libmpv (`libmpv2`). Recording a voice message there needs `parecord`, `pactl` and `ffmpeg` on the machine that runs iolite.

iOS and macOS take the Swift package of [apple/](apple/), which the app and its extensions share. Its tests run with `swift test --build-system native` in that folder: the default build system of Xcode 27 does not link them. A build for a device, and any build for macOS, needs a provisioning profile with Push Notifications and App Groups, and one with App Groups for the share extension of iOS, which Xcode makes once signed in to the team.

On macOS, a debug build is an app of its own, `com.nogringo.iolite.dev`: it shares neither the accounts nor the files of an iolite installed on the same Mac. Flutter does not ask Xcode for the profiles of macOS, so build it once from Xcode on a new Mac. Its extension goes without the filtering of notifications, which Apple grants to one identifier: what iolite would hide shows as "New message". Its pushes need `com.nogringo.iolite.dev` in the `topics` of the push server.

The `chat_*_test.dart` files that start from [test/chat_devices.dart](test/chat_devices.dart) run two accounts against a local relay and check where each wrap lands: [chat_service_test.dart](test/chat_service_test.dart) for the messages, [chat_relays_test.dart](test/chat_relays_test.dart), [chat_changes_test.dart](test/chat_changes_test.dart) for what is edited or leaves, and [chat_files_test.dart](test/chat_files_test.dart). [calls_test.dart](test/calls_test.dart) does the same for the calls, with a stand-in for WebRTC. They wait less than the app does, see [test/quick_delays.dart](test/quick_delays.dart).

## Release

1. Raise the version and the build number in [pubspec.yaml](pubspec.yaml), and give the version its section in [CHANGELOG.md](CHANGELOG.md), which becomes the text of the release.
2. Push the tag `v<version>`. [release.yml](.github/workflows/release.yml) runs the tests, makes the packages of Android, Linux and Windows, starts those of Linux and Windows, and puts them all in a draft release. Started by hand, it does the same without a release.
3. On a Mac whose Xcode is signed in to the team and that has [appdmg](https://github.com/LinusU/node-appdmg) (`npm install -g appdmg`), run `tool/release_macos.sh`, which has Apple notarize the app and lays out the disk image from [macos/dmg/](macos/dmg/), then add the disk image to the draft: `gh release upload v<version> build/macos/release/*.dmg`.
4. Publish the draft.

The packages of Android are signed with the key in the secrets `ANDROID_KEYSTORE_BASE64` (a PKCS #12 file, whose key is named `iolite`) and `ANDROID_KEYSTORE_PASSWORD`. Android only updates iolite with a package signed by that same key. A build from source takes the debug key, unless `android/key.properties` names another. [assetlinks.json](web/.well-known/assetlinks.json) names the certificate of that key: with any other, the addresses users share open the browser.

## New versions

iolite looks for a newer version once a day, and offers it on the home screen until the user takes it or dismisses it. A dismissed version is not offered again, the next one is.

- On Android, Linux, macOS and Windows, it reads the latest release from the API of GitHub, which learns the IP address of the device. The button downloads the package iolite was installed from, which it knows by the end of its name: whoever renames the packages of [release.yml](.github/workflows/release.yml) also changes [release_package_io.dart](lib/src/release_package_io.dart). Without such a package, it opens the page of the release. A setting turns this off.
- In a browser, it reads the `version.json` of its own site and offers to load the page again. Each deployment has a number of its own, the one of the run of [pages.yml](.github/workflows/pages.yml), since the version only changes with a release.
- Nothing on iOS, nor on an Android where Zapstore or Obtainium installed iolite: they update it.
- `RELEASES` names another address that answers as GitHub does. An empty one leaves this out, but in a browser.

## Finding people

A new conversation starts with a name, an address or a QR code. A name is looked for among the people the user already talks to, then those they follow (NIP-02), then on [Agate](https://github.com/nogringo/agate), a relay that searches the profiles (NIP-50) of the people on [nostr-allowlist](https://github.com/nogringo/nostr-allowlist) and of those they follow. The search above the conversations also takes an npub, an nprofile or a link that holds one, and offers to write to that person when no conversation is with them yet.

- The names of the people the user follows are read from the indexers alone, a few requests for all of them. The relays of one of them are only asked once the user picks that person.
- Agate learns the names typed there and the IP address of the device, not the identity of the user: iolite does not authenticate to it. What looks like a key, an address or a longer text is not sent.
- Someone it does not find may exist, such as a friend who just arrived on Nostr. Their address or their QR code still works.
- Many people go by the same name. Agate does not check the addresses of the profiles (NIP-05), so iolite asks their domain and shows an address only once confirmed, and the npub otherwise. That domain and the server of the picture learn the IP address of the device. Neither is asked about someone who waits among the message requests.
- `SEARCH_RELAY` names another relay. An empty one leaves the search out.

## Message requests

What comes from someone the user neither follows, wrote to nor accepted waits among the message requests. Those from people on [nostr-allowlist](https://github.com/nogringo/nostr-allowlist), a public list of keys that take part in good faith, come first and read "Good reputation". The request itself names the list, behind Details.

- The list changes nothing else. Someone on it is still a stranger: their call does not ring, and their picture, the images they send and their link previews wait until the user accepts them.
- Someone who is not on the list is unknown, not bad: a friend who just arrived on Nostr is not on it. Their request is shown and notified as before.
- In a group, only those who wrote there count, since anyone can name someone on the list in a group.
- The device downloads the whole list from GitHub, at most once a day, and keeps the last copy. GitHub learns the IP address of the device, and nothing of who writes to the user.
- `ALLOWLIST` names another list, by the address of a file with one key in hex per line. An empty one leaves the list out.

## Calls

Voice and video calls between two people follow [NIP-AC](https://github.com/nostr-protocol/nips/pull/2301), a draft. The relays carry what sets up the call, and WebRTC carries the sound and the picture, encrypted from one device to the other.

- Only the people the user follows, wrote to or accepted make iolite ring. Anyone else gets no answer at all, so a call does not tell them that the user is there.
- The two devices reach each other directly when they can. By default, public STUN servers tell each device its own IP address, and carry nothing of the call. When the two networks both refuse what comes from outside, as some mobile networks do, a TURN server carries the call, encrypted. iolite finds it by itself: an [iolite-server](docs/services.md#5-turn-server) newer than 0.5.0 names its own in the NIP-11 document of its relay, and serves the users who receive their messages there. One of the two sides is enough.
- The two devices learn the IP address of each other, unless a setting hides it. The call then only goes through the TURN server, whose address is all the other learns. Without such a server, there is no call.
- `ICE_SERVERS` names other servers, as a JSON list of the [`RTCIceServer`](https://developer.mozilla.org/en-US/docs/Web/API/RTCIceServer) of WebRTC. Those of TURN also serve when the address is hidden:

    ```bash
    flutter run '--dart-define=ICE_SERVERS=[{"urls":["turn:turn.example.com:3478"],"username":"...","credential":"..."}]'
    ```

- Where iolite is closed, a call rings on Android and on an iPhone, with notifications on and a message relay that takes the kind 21059 and wakes the device for it, such as an iolite-server newer than 0.4.0. An Android that stays connected by itself only needs the relay to take that kind. The list of the message relays says which ones refuse it. Someone whose message relays all refuse it can neither be called nor call, since the answer comes back through them: iolite tests them at the first call, and says so. On an iPhone, the device must hold the key of the identity: with a bunker, only iolite running rings. On macOS, in a browser and on a computer, a call rings while iolite runs.
- On an iPhone, a call is one of the system (CallKit): it rings as a phone call does, on the lock screen too, and a focus of the user keeps it silent. It stays out of the recent calls of the phone, which iOS sends to iCloud.
- Under a VPN, a call only goes through the VPN on Android and iOS, and the other learns the address of the VPN alone. Through a VPN that carries no UDP, such as Tor, a call needs the TURN server, which also takes TCP. On macOS, WebRTC would go around the VPN, so iolite makes no call while one is on. In a browser, on Linux and on Windows, iolite does not see the VPN: the browser or WebRTC decides, and the other may learn the address it hides.
- There are no group calls.

## Layout

- [lib/src/data_keys/](lib/src/data_keys/): the list of data keys, the signers of the keys this device can reach, the relay list of each key ([data_relay_lists.dart](lib/src/data_keys/data_relay_lists.dart)), how what they sign reaches those relays, and how it leaves them ([data_deletions.dart](lib/src/data_keys/data_deletions.dart)).
- [lib/src/self_list.dart](lib/src/self_list.dart): how a list the identity encrypts to itself is fetched and published: the one of the data keys, and the private relays where the data was before ([private_relays.dart](lib/src/private_relays.dart)), which are only read.
- [lib/src/chat/](lib/src/chat/): messages, reactions, files and state (read markers, drafts) on top of NIP-59. [chat_service.dart](lib/src/chat/chat_service.dart) receives, sends and deletes them, and leaves the rest to the classes beside it. [message_index.dart](lib/src/chat/message_index.dart) has what the device holds in memory and the order of the messages, and [data_state.dart](lib/src/chat/data_state.dart) the state the data keys sign. [identity_relays.dart](lib/src/chat/identity_relays.dart) has the relays where the identity receives, and [relay_histories.dart](lib/src/chat/relay_histories.dart) reads what they and the data relays hold, page after page ([relay_history.dart](lib/src/chat/relay_history.dart)). [recipient_relays.dart](lib/src/chat/recipient_relays.dart) finds where the people it writes to receive. A file goes out through [file_uploads.dart](lib/src/chat/file_uploads.dart), comes in through [file_downloads.dart](lib/src/chat/file_downloads.dart), and waits in [pending_files.dart](lib/src/chat/pending_files.dart) while it is on its way. [file_servers.dart](lib/src/chat/file_servers.dart) asks a file server what dostr_blossom does not: a download with a token, and the rest of one that was cut. [scheduled.dart](lib/src/chat/scheduled.dart) follows what is to be sent later: [scheduler_client.dart](lib/src/chat/scheduler_client.dart) talks to the scheduler that holds it, and [scheduler_directory.dart](lib/src/chat/scheduler_directory.dart) finds others and tries them. [file_copies.dart](lib/src/chat/file_copies.dart) keeps the files on two servers for the next devices, and checks that they still have them. [refusing_servers.dart](lib/src/chat/refusing_servers.dart) knows the servers that take no encrypted file.
- [lib/src/calls/](lib/src/calls/): the calls. [calls.dart](lib/src/calls/calls.dart) follows a call from its offer to its end, [call_signals.dart](lib/src/calls/call_signals.dart) has the events of NIP-AC, and [webrtc_link.dart](lib/src/calls/webrtc_link.dart) the connection between the two devices. [call_relays.dart](lib/src/calls/call_relays.dart) finds the server that carries it when needed. [call_network.dart](lib/src/calls/call_network.dart) keeps that connection to the VPN of the user, with [CallNetworks.kt](android/app/src/main/kotlin/com/nogringo/iolite/CallNetworks.kt) and [CallNetworks.swift](apple/Runner/CallNetworks.swift). [call_alerts.dart](lib/src/calls/call_alerts.dart) rings and notifies, on Android through [SystemCalls.kt](android/app/src/main/kotlin/com/nogringo/iolite/SystemCalls.kt), which shows a call over the lock screen and keeps it when the user leaves, and on iOS through CallKit ([SystemCalls.swift](ios/Runner/SystemCalls.swift)), which decides when the sound begins. The simulator has no CallKit to show, so there iolite takes the sound by itself.
- [lib/src/media_metadata.dart](lib/src/media_metadata.dart): takes out of a photo or a film what its camera wrote beside it.
- [lib/src/link_previews.dart](lib/src/link_previews.dart): the preview of the first page a message names, which the device reads from the page itself (Open Graph). An address that leads straight to an image of at most 2 MB shows the image in its place, and one that leads to a larger image or to a video shows a card with its type and its size. Its site learns who reads it, as the server of an image does, so it is shown under the same conditions: for the messages of the user and of the conversations they accepted. Only an address of the internet is asked, never one of the device or of its network. Not on the web, where few sites let another page read theirs.
- [lib/src/cashu_tokens.dart](lib/src/cashu_tokens.dart): the Cashu tokens in a message, which show as cards. Only the mint knows whether a token was claimed, and it would learn the address of the device and when the message is read, so [cashu_checks.dart](lib/src/chat/cashu_checks.dart) asks it (NUT-07) when the user presses Check, and never by itself. A mint on the device or its network is not asked, nor one about a token of a keyset of the version 3, whose curve iolite does not have. A token that was claimed stays so: the device keeps its hash, and the card says it at the next launch.
- [lib/src/kept_profiles.dart](lib/src/kept_profiles.dart) and [lib/src/kept_pictures.dart](lib/src/kept_pictures.dart): the names and the pictures of people, kept from one launch to the next.
- [lib/src/people_search.dart](lib/src/people_search.dart): how someone is found by their name (see [Finding people](#finding-people)).
- [lib/src/allowlist.dart](lib/src/allowlist.dart): the list whose keys have their message requests first (see [Message requests](#message-requests)).
- [lib/src/updates.dart](lib/src/updates.dart): looks for a newer version of iolite (see [New versions](#new-versions)).
- [lib/src/signers/](lib/src/signers/): how a signer is saved and restored, for the identity and the data keys alike, and the identities a device keeps to move between them.
- [lib/src/storage/](lib/src/storage/): local data, in SQLite on native platforms and IndexedDB on the web. A file is beside the database rather than in it, but on the web ([local_file.dart](lib/src/storage/local_file.dart)).
- [lib/src/services.dart](lib/src/services.dart): what lives as long as the app, and the session of the logged identity. Only one identity has a session at a time.
- [lib/src/server_list_editor.dart](lib/src/server_list_editor.dart): how the identity changes its file servers, those where it receives files (kind 11708) and those where it puts its own (kind 10063). [file_server_repair.dart](lib/src/file_server_repair.dart) replaces the second ones when they refuse the files.
- [lib/src/vanish.dart](lib/src/vanish.dart): how the relays are asked to forget a key, when the account is deleted or a data key is replaced. Those that ignore such a request are asked to delete what iolite knows of instead ([deletions.dart](lib/src/deletions.dart)).
- [lib/src/push/](lib/src/push/): the notifications. [push_subscriptions.dart](lib/src/push/push_subscriptions.dart) has the message relays wake the device, through a distributor on Android ([push_device.dart](lib/src/push/push_device.dart)), the browser ([browser_push_web.dart](lib/src/push/browser_push_web.dart)) or Apple ([apple_push.dart](lib/src/push/apple_push.dart)). On an Android without a distributor, [live_connection.dart](lib/src/push/live_connection.dart) listens to them instead, while [ConnectionService.kt](android/app/src/main/kotlin/com/nogringo/iolite/ConnectionService.kt) keeps iolite running. [push_delivery.dart](lib/src/push/push_delivery.dart) turns a push into a message, and [message_notifications.dart](lib/src/push/message_notifications.dart) shows it, by way of the system of each platform ([notification_shelf.dart](lib/src/push/notification_shelf.dart)). What strangers write is neither named nor quoted there.
- [lib/src/ui/markdown.dart](lib/src/ui/markdown.dart): how the text of a message reads, with its web addresses, the names of the people it mentions, bold, italics, code and lists. Other NIP-17 apps show the marks as they were typed, so iolite draws no more than that, and shows the address of a link whose text says something else.
- [apple/](apple/): what iOS and macOS add. The notification service extension opens what a push brings and words it as [message_notifications.dart](lib/src/push/message_notifications.dart) would, from what iolite writes for it, and has a call ring on an iPhone ([IncomingCall.swift](apple/Sources/IoliteNotifications/IncomingCall.swift)). [apple/Runner/ApplePush.swift](apple/Runner/ApplePush.swift) is the side of the app.
- [lib/src/desktop_tray.dart](lib/src/desktop_tray.dart): the tray of Linux and Windows, where iolite stays once its window is closed. A second launch shows the window of the first.
- [lib/src/links.dart](lib/src/links.dart): the address a user shares, a page of the web version that names them after the `#`, and the `nostr:` links. The system gives iolite both on Android, iOS and macOS, the first through [web/.well-known/](web/.well-known/), which names the apps the page trusts. Both open the conversation with a person, once there is an account to write from.
- [lib/src/shares.dart](lib/src/shares.dart): what other apps share with iolite on Android and iOS. The user picks the conversation, and it waits in its message field until they send it. On Android, [Shares.kt](android/app/src/main/kotlin/com/nogringo/iolite/Shares.kt) copies the files, and refuses the addresses of the disk and of iolite itself: any app could otherwise have it offer its own database. On iOS, the [share extension](ios/ShareExtension/ShareViewController.swift) leaves them in the App Group ([Share.swift](apple/Sources/IoliteShared/Share.swift)), then opens iolite. The system does not learn who the user writes to: no conversation is offered in its share menu.
- [lib/src/ui/](lib/src/ui/): the screens. [chat_view.dart](lib/src/ui/chat_view.dart) is a conversation: [message_bubble.dart](lib/src/ui/message_bubble.dart) draws a message, [message_menu.dart](lib/src/ui/message_menu.dart) opens its menu and has the gestures of a touch screen, [message_reactions.dart](lib/src/ui/message_reactions.dart) shows its reactions, and [chat_bars.dart](lib/src/ui/chat_bars.dart) has what stands above the message field. On macOS, the headers of the screens take the place of the title bar: [window_header.dart](lib/src/ui/window_header.dart) keeps them clear of the buttons of the window, and [MainFlutterWindow.swift](macos/Runner/MainFlutterWindow.swift) has the window follow a drag on them. [mpv_video_player.dart](lib/src/ui/mpv_video_player.dart) plays the films on Linux and Windows, where `video_player` has nothing.
- [lib/l10n/](lib/l10n/): the texts of the screens, in English ([app_en.arb](lib/l10n/app_en.arb), the template), German, Spanish, Finnish, French, Italian, Japanese, Portuguese, Brazilian Portuguese, Russian and Simplified Chinese. A text a language lacks shows in English. `flutter pub get` generates the Dart classes from them.
- [lib/src/language.dart](lib/src/language.dart): the language picked on this device, from the settings, the login screen, or the account menu while the account is being set up. Without one, iolite follows the system. A new `.arb` file is enough to add a language to the choice. The names of the emojis ([emoji_choice.dart](lib/src/ui/emoji_choice.dart)), the settings of iOS and macOS (`CFBundleLocalizations` in both `Info.plist`), the texts these two show themselves (why iolite asks for the camera, the microphone or the photos, in the `InfoPlist.xcstrings` of [iOS](ios/Runner/InfoPlist.xcstrings) and [macOS](macos/Runner/InfoPlist.xcstrings), and a push not worded yet, in [Localizable.xcstrings](apple/Runner/Localizable.xcstrings)) and the Windows installer ([setup.iss](windows/packaging/exe/setup.iss)) have their own list.
