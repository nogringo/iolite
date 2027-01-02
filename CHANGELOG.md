# Changelog

## 0.6.0

New:

- **Images behind an address**: an address that leads straight to an image shows the image in its place, and a tap opens it larger, to copy or save it. An address that leads to a video, or to an image of more than 2 MB, shows a card with its size, which opens it. The site learns your IP address, as with the preview of a page, so iolite only does this for your own messages and in the conversations you accepted. Not in the web version.

Fixed:

- A link to a YouTube video shows its preview, with the title and the image.
- The address of an image or of a video reads "Image" or "Video" in the list of conversations, in the quote of an answer, in the notifications and for a screen reader. It used to show whole.

### Which file

| System | File |
| --- | --- |
| Android 7 or newer | `android-arm64.apk` for almost every phone, `android.apk` for the others |
| Ubuntu 24.04, Debian 13 or newer | `linux-x64.deb` |
| Other Linux, of 2024 or newer | `linux-x64.AppImage`, which needs GTK 3, and GStreamer with its base and good plugins |
| macOS 12 or newer | `macos.dmg`, for Apple and Intel processors |
| Windows 10 or newer | `windows-x64-setup.exe`, or `windows-x64.zip` to run it without installing |

Windows does not know the publisher of iolite yet: at the first start, SmartScreen asks to confirm with "More info", then "Run anyway".

## 0.5.0

Update iolite on all your devices: from now on, an older version does not see it when you change the servers that keep the copy of your messages.

New:

- **The copy of your messages** stays where it is, but the list of the servers that hold it now belongs to iolite alone, so your other apps no longer change it. This list does not say who you are, and anyone can read it. It was encrypted until now: if you chose a server that iolite does not offer, iolite asks you before it makes the address public.
- **Servers that only take messages from people they know**: when one of them refuses your message, "Identify myself" under the message tells it who you are, and the message leaves. iolite asks once per person and server, and says first what that server will see: your account, who you write to and when, never what you write.
- **Cashu tokens**: the card of a token has a button that asks its mint whether it was claimed. iolite never asks by itself, since the mint learns your IP address and when you read the message.
- **Search**: paste an npub, an nprofile or a link that holds one in the search above the conversations, and a tap opens the conversation with that person.
- **Names and notes**: the dialog where you name someone also shows their npub, with a button that copies it.

Fixed:

- The names and the pictures of people show at once when iolite opens. They stay on the device from one launch to the next, and deleting an account from the device erases them.
- A message to someone whose servers do not answer says so, and Details shows which ones. If this person moves to other servers meanwhile, the message goes there by itself. It used to wait without a word.
- A request that waits in your signer no longer moves the screen: its card floats over it, and only shows after five seconds.
- Logging in with a bunker or an extension waits for your approval as long as it takes, and going back stops the wait. It used to give up after 10 minutes.
- A draft written just as iolite opens asks your signer for one signature, not two.
- "Try again" on a message relay shows what the new check finds, not what an older one still running says after it.
- On macOS, a window resized from its left or bottom edge keeps the size you gave it.

### Which file

| System | File |
| --- | --- |
| Android 7 or newer | `android-arm64.apk` for almost every phone, `android.apk` for the others |
| Ubuntu 24.04, Debian 13 or newer | `linux-x64.deb` |
| Other Linux, of 2024 or newer | `linux-x64.AppImage`, which needs GTK 3, and GStreamer with its base and good plugins |
| macOS 12 or newer | `macos.dmg`, for Apple and Intel processors |
| Windows 10 or newer | `windows-x64-setup.exe`, or `windows-x64.zip` to run it without installing |

Windows does not know the publisher of iolite yet: at the first start, SmartScreen asks to confirm with "More info", then "Run anyway".

## 0.4.0

New:

- **Mentions**: someone a message mentions by their Nostr address goes by their name in the sentence. A tap opens the conversation with them. The list of conversations, the quotes and the notifications show the name too.
- **Public posts**: the address of a public note, an article or another post shows as a card, which opens it in the Nostr app of your device, or else on njump.me (always there on iOS, macOS and the web). iolite does not load the post by itself, since that could tell the sender when you read the message.
- **On macOS**, the headers take the place of the title bar, and the open conversation follows the width of the window, with its draft.
- **Drafts**: when someone cannot be written to for now, the conversation says so first, with the reason behind Details, and you can still write a draft.

Fixed:

- Messages reach the people whose relays ask for proof of work. A message that such a relay refused goes out again by itself.
- A message that the servers of someone refuse reads as not sent, and Details shows what each one answered. It used to wait without a word.
- A call that cannot reach someone no longer blames the connection: iolite says that this person cannot receive calls, or that your own relays take none and where to change it. The check of a message relay also says when it takes no calls.
- `relay.dreamith.to` is no longer offered among the relays that protect your messages, since it shows them to anyone.
- The web version takes nothing from Google any more: its drawing engine and its fonts are served with iolite.
- On iOS and macOS, a notification shows a few words in place of a Cashu token, a Lightning invoice or the address of a public post.
- A relay removed from a list stays on its row, struck through, until you save, and can be kept.
- The date of a message from another year says its year in the list of conversations and in the search results.

### Which file

| System | File |
| --- | --- |
| Android 7 or newer | `android-arm64.apk` for almost every phone, `android.apk` for the others |
| Ubuntu 24.04, Debian 13 or newer | `linux-x64.deb` |
| Other Linux, of 2024 or newer | `linux-x64.AppImage`, which needs GTK 3, and GStreamer with its base and good plugins |
| macOS 12 or newer | `macos.dmg`, for Apple and Intel processors |
| Windows 10 or newer | `windows-x64-setup.exe`, or `windows-x64.zip` to run it without installing |

Windows does not know the publisher of iolite yet: at the first start, SmartScreen asks to confirm with "More info", then "Run anyway".

## 0.3.0

New:

- **Finding people**: a new conversation starts with a name. iolite looks for it among the people you already talk to, those you follow, then on Agate, a relay that searches profiles. It shows the address of someone only once their domain confirms it. Agate learns the names you type and your IP address, not who you are.
- **A simpler start**: one field takes an nsec, a backup or a bunker address, and one button finds your signer. A pasted nsec opens your messages at once.
- **Plain words**: the screens speak of messages, backups and people. The keys, the relays and the servers wait in Advanced. When something is wrong, a notice says what it means for you, with one button that repairs it.
- **Your files on a new device**: a new device finds your photos and your other files again, those you sent and those you received. iolite keeps a copy of each with two operators, encrypted under another key. The files of messages that disappear, and those of strangers you did not accept, are not copied.
- **New messages**: a conversation opens at the first message you have not read, under a "New messages" line. When you scroll up, a button leads back to the latest message and counts what came meanwhile.
- **Names and notes**: give someone a name and a note that only you see, on all your devices. The name takes the place of the public one everywhere in iolite, calls and notifications included.
- **Invitations**: the address you share is now a web page that says who invites, and opens a conversation with you with nothing to install. Where iolite is installed, on Android, iOS and macOS, it opens there.
- **Notes to yourself**: one tap opens them, from the home screen or from a new conversation.
- **Sent**: the last message says when it was sent, and the last note to yourself when it is saved, or that it is on this device only.
- **On a touch screen**, a long press on a message opens its menu, and a swipe to the right answers it.
- **New versions**: on Android, Linux, macOS and Windows, the home screen says when a newer version is out, and offers the right package. iolite asks GitHub once a day, which learns your IP address, and a setting turns this off. Where Zapstore or Obtainium installed iolite, they update it and iolite asks nothing.
- **Weekly checks**: iolite asks your relays and your file servers whether they still hold what they took, sends again what they lost, and replaces or offers to replace those that keep losing it.
- Someone who never said where they receive messages can now be written to, on the relays of their profile. The conversation says that they may not see it.

Fixed:

- Messages read on one device no longer become unread when another one catches up later.
- Two devices that change the same thing in the same second no longer each keep their own version.
- What you delete also leaves the relays when the clock of a device was ahead.
- Some file servers refuse encrypted files. iolite no longer proposes `blossom.yakihonne.com`, which does, and offers to replace one of yours that refuses them.
- If your identity never said where it receives messages, iolite publishes it when you log in, instead of telling you that nobody can write to you.
- The home screen offers the notifications from the first conversation, even if you put off the backup.
- A message request from someone on nostr-allowlist reads "Good reputation", and says where that comes from behind Details.
- A button that copies offers to copy again after three seconds.
- The number of unread messages is easier to read in the dark theme.

### Which file

| System | File |
| --- | --- |
| Android 7 or newer | `android-arm64.apk` for almost every phone, `android.apk` for the others |
| Ubuntu 24.04, Debian 13 or newer | `linux-x64.deb` |
| Other Linux, of 2024 or newer | `linux-x64.AppImage`, which needs GTK 3, and GStreamer with its base and good plugins |
| macOS 12 or newer | `macos.dmg`, for Apple and Intel processors |
| Windows 10 or newer | `windows-x64-setup.exe`, or `windows-x64.zip` to run it without installing |

Windows does not know the publisher of iolite yet: at the first start, SmartScreen asks to confirm with "More info", then "Run anyway".

## 0.2.0

New:

- **Languages**: iolite also reads in German, Spanish, Finnish, Italian, Japanese, Portuguese, Brazilian Portuguese, Russian and Simplified Chinese. It follows the language of the system, and the settings offer the others.
- **Lightning invoices** show as a card, with their amount and when they expire. A button opens the wallet of the device to pay, another copies the invoice.
- **Cashu tokens** show as a card, with their amount and their mint, and a button that copies them. iolite asks nothing to the mint, which would learn who reads the message, so the card does not tell whether the token was already claimed.
- **Signers**: on a computer and in a browser, a button opens the signer of the device, such as Peridot, with no code to scan nor address to copy. A bunker is told which permissions iolite needs, so that you can grant them once.

Fixed:

- A conversation you answered from another client no longer counts as unread.
- A request that waits in your signer no longer covers the top of the screens, and says what to do.
- Your signer is asked for nothing before you chose your first data key, and shows the icon of iolite.
- Going back from a step of the login gives up on the signer it waited for, and returns to the choices.
- The call button is disabled for someone who cannot be reached, instead of opening the microphone first.
- In a wide window, the keyboard and screen readers go through the list before the conversation. Screen readers also get the names of the fields once something is typed, and which account is in use.

### Which file

| System | File |
| --- | --- |
| Android 7 or newer | `android-arm64.apk` for almost every phone, `android.apk` for the others |
| Ubuntu 24.04, Debian 13 or newer | `linux-x64.deb` |
| Other Linux, of 2024 or newer | `linux-x64.AppImage`, which needs GTK 3, and GStreamer with its base and good plugins |
| macOS 12 or newer | `macos.dmg`, for Apple and Intel processors |
| Windows 10 or newer | `windows-x64-setup.exe`, or `windows-x64.zip` to run it without installing |

Windows does not know the publisher of iolite yet: at the first start, SmartScreen asks to confirm with "More info", then "Run anyway".

## 0.1.0

The first release of iolite, for Android, Linux, macOS and Windows. The web version is at https://iolite.uid.ovh, and an iPhone or an iPad can add it to its home screen.

iolite is a client for the private messages of Nostr (NIP-17). Your identity key signs and opens only what involves other people. Data keys keep the rest: the copies of your messages, your drafts, what you read, who you blocked.

- **Messages**, to one person or to a group: replies, reactions, edits, deletions, forwarding, drafts, search, and messages that disappear or go out at a later date.
- **Files**, pictures, films and voice messages, encrypted, up to 100 MB each and ten at once. What a camera writes beside a picture, such as where it was taken, is taken out.
- **Voice and video calls** between two people. The sound and the picture go from one device to the other, encrypted, and a setting hides your IP address from the other.
- **Requests** of strangers wait apart, and nothing they send loads by itself until you accept them.
- **Notifications** without Google: through UnifiedPush on Android, or a connection iolite keeps itself. Through Apple on macOS, encrypted. From the tray on Linux and Windows.
- **Your keys**: a new account in one tap, or your own with a signer app (NIP-55), a bunker (NIP-46) or an nsec. Several accounts, in English or in French.

Good to know:

- What iolite adds to Nostr is young: the format of the data keys, the calls (NIP-AC) and the wake-ups by the relays (NIP-9a) are drafts, and may still change.
- Back up your keys from the settings. Uninstalling iolite erases those that are only there.
- Other clients read the messages, but few of them read the calls, the edits or the timers.

### Which file

| System | File |
| --- | --- |
| Android 7 or newer | `android-arm64.apk` for almost every phone, `android.apk` for the others |
| Ubuntu 24.04, Debian 13 or newer | `linux-x64.deb` |
| Other Linux, of 2024 or newer | `linux-x64.AppImage`, which needs GTK 3, and GStreamer with its base and good plugins |
| macOS 12 or newer | `macos.dmg`, for Apple and Intel processors |
| Windows 10 or newer | `windows-x64-setup.exe`, or `windows-x64.zip` to run it without installing |

On Linux, iolite keeps your keys in the keyring of the desktop, such as GNOME Keyring or KWallet, and does not open without one.

Windows does not know the publisher of iolite yet: at the first start, SmartScreen asks to confirm with "More info", then "Run anyway".
