# Changelog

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
