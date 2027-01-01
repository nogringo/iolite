import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:collection/collection.dart' show lowerBound;
import 'package:crypto/crypto.dart';
import 'package:dostr_core/dostr_core.dart' show RelayUrl;
import 'package:dostr_nip01/dostr_nip01.dart';
import 'package:dostr_nip19/dostr_nip19.dart';

export '../storage/local_file.dart' show kMaxFileBytes;

const kChatMessageKind = 14;
const kFileMessageKind = 15;
const kDeletionKind = 5;
const kReactionKind = 7;

/// The most that is read from the inbox servers of the user, where anyone puts
/// files: the limit of what iolite sends, with the tag of its encryption.
const kMaxReceivedBytes = 100 * 1000 * 1000 + 16;
const kReportKind = 1984;

/// The types of a NIP-56 report, named as they are written in its tag.
enum ReportType {
  spam,
  impersonation,
  illegal,
  nudity,
  profanity,
  malware,
  other,
}

/// The sha256 of the sorted participant pubkeys, the user's included.
String conversationIdOf(Iterable<String> participants) {
  final sorted = participants.toSet().toList()..sort();
  return sha256.convert(utf8.encode(sorted.join())).toString();
}

/// How the deletion of the message [id] by [author] is kept. Only the author
/// of a message takes it back, and anyone can name an id.
String deletionOf(String id, String author) => '$id:$author';

/// How it is kept that the user removed the message [id], whoever wrote it.
String removalOf(String id) => '$id:';

/// The time of [rumor] in milliseconds: its `created_at`, and the `ms` tag
/// iolite adds to order what one device sends within a second.
int timeOf(Nip01Event rumor) {
  for (final tag in rumor.tags) {
    if (tag.length < 2 || tag[0] != 'ms') continue;
    final ms = int.tryParse(tag[1]);
    if (ms != null && ms >= 0 && ms < 1000) return rumor.createdAt * 1000 + ms;
  }
  return rumor.createdAt * 1000;
}

/// The tags of a message iolite sends at [time], in milliseconds, when the
/// last message its sender saw in the conversation is [followed].
List<List<String>> orderTagsOf(int time, MessageHeader? followed) => [
  ['ms', '${time % 1000}'],
  if (followed != null) ['after', followed.id, '${followed.time}'],
];

final _eventId = RegExp(r'^[0-9a-f]{64}$');

/// The message [rumor] says its sender saw last in its conversation, with the
/// time of that message when it gives it.
({String id, int? at})? _afterIn(Nip01Event rumor) {
  for (final tag in rumor.tags) {
    if (tag.length > 1 && tag[0] == 'after' && _eventId.hasMatch(tag[1])) {
      return (id: tag[1], at: tag.length > 2 ? int.tryParse(tag[2]) : null);
    }
  }
  return null;
}

/// A group name on one line, as it is sent and shown.
String cleanSubject(String subject) =>
    subject.replaceAll(RegExp(r'\s+'), ' ').trim();

/// NIP-40: when [event] expires, in seconds, or null when it stays.
int? expirationOf(Nip01Event event) =>
    int.tryParse(event.getFirstTag('expiration') ?? '');

/// Whether the queue would refuse [event]: its time has passed.
bool hasExpired(Nip01Event event) {
  final expiration = expirationOf(event);
  return expiration != null &&
      expiration * 1000 <= DateTime.now().millisecondsSinceEpoch;
}

final _hex = RegExp(r'^([0-9a-fA-F]{2})+$');
final _sha256Hex = RegExp(r'^[0-9a-f]{64}$');

String hexOf(List<int> bytes) =>
    bytes.map((byte) => byte.toRadixString(16).padLeft(2, '0')).join();

final _random = Random.secure();

Uint8List randomBytes(int length) =>
    Uint8List.fromList([for (var i = 0; i < length; i++) _random.nextInt(256)]);

/// NIP-17 does not say how a key and a nonce are written: hex as most clients
/// do, or base64.
Uint8List? _bytesOf(String? text) {
  if (text == null || text.isEmpty) return null;
  if (_hex.hasMatch(text)) {
    return Uint8List.fromList([
      for (var i = 0; i < text.length; i += 2)
        int.parse(text.substring(i, i + 2), radix: 16),
    ]);
  }
  try {
    return base64.decode(base64.normalize(text));
  } on FormatException {
    return null;
  }
}

/// The tag of a message that answers [message], as NIP-17 writes it on a
/// kind 15. A wrap lives on no relay worth naming.
List<String> replyTagOf(ChatMessage message) => ['e', message.id, '', 'reply'];

/// NIP-10: the `e` tag marked `reply` names the message [rumor] answers, or
/// the last one that is not a mention.
String? _replyToIn(Nip01Event rumor) {
  String? markerOf(List<String> tag) => tag.length > 3 ? tag[3] : null;
  final named = [
    for (final tag in rumor.tags)
      if (tag.length > 1 && tag[0] == 'e' && markerOf(tag) != 'mention') tag,
  ];
  final marked = named.where((tag) => markerOf(tag) == 'reply');
  return (marked.firstOrNull ?? named.lastOrNull)?[1];
}

/// The NIP-21 address of an event, as a client that quotes writes it in the
/// text.
final _eventAddress = RegExp(r'nostr:(?:note|nevent)1[02-9ac-hj-np-z]+');

final _shortcode = RegExp(r'^[A-Za-z0-9_-]+$');

/// NIP-30: the images [event] puts in place of `:shortcode:`, by shortcode.
/// Only those served over https.
Map<String, Uri> customEmojisOf(Nip01Event event) => {
  for (final tag in event.tags)
    if (tag.length > 2 && tag[0] == 'emoji' && _shortcode.hasMatch(tag[1]))
      if (Uri.tryParse(tag[2]) case final url? when url.isScheme('https'))
        tag[1]: url,
};

String? _eventIdIn(String address) => switch (Nip19Entity.tryDecode(address)) {
  Note(:final eventId) || Nevent(:final eventId) => eventId,
  _ => null,
};

/// NIP-17: the events [rumor] cites, in its `q` tags and in its content.
List<String> _citedIn(Nip01Event rumor) => {
  for (final tag in rumor.tags)
    if (tag.length > 1 && tag[0] == 'q') tag[1],
  for (final match in _eventAddress.allMatches(rumor.content))
    ?_eventIdIn(match[0]!),
}.toList();

/// The encrypted file a NIP-17 kind 15 points to.
class ChatFile {
  static const algorithm = 'aes-gcm';

  final String url;

  /// What the file is, before encryption.
  final String mimeType;
  final Uint8List key;
  final Uint8List nonce;

  /// The sha256 of the encrypted file, null when the message does not say.
  final String? sha256;

  /// The other places that hold the encrypted file.
  final List<String> fallbacks;

  /// In pixels, when the message says them.
  final int? width, height;

  /// Of the encrypted file, in bytes.
  final int? size;

  const ChatFile({
    required this.url,
    required this.mimeType,
    required this.key,
    required this.nonce,
    this.sha256,
    this.fallbacks = const [],
    this.width,
    this.height,
    this.size,
  });

  /// This file once it is at [urls].
  ChatFile at(List<String> urls) => ChatFile(
    url: urls.first,
    mimeType: mimeType,
    key: key,
    nonce: nonce,
    sha256: sha256,
    fallbacks: urls.skip(1).toList(),
    width: width,
    height: height,
    size: size,
  );

  bool get isImage => mimeType.startsWith('image/');
  bool get isVideo => mimeType.startsWith('video/');
  bool get isAudio => mimeType.startsWith('audio/');
  bool get isPdf => mimeType == 'application/pdf';

  /// Null for a rumor iolite cannot open: another algorithm, a key that is
  /// not one of AES, or an address that is not on the web.
  static ChatFile? tryFromRumor(Nip01Event rumor) {
    final url = rumor.content.trim();
    return _isWebUrl(url) ? fromTags(rumor.tags, url: url) : null;
  }

  /// The file that [toTags] described.
  static ChatFile? fromTags(List<List<String>> tags, {String url = ''}) {
    String? tag(String name) =>
        tags.where((tag) => tag.length > 1 && tag[0] == name).firstOrNull?[1];
    if (tag('encryption-algorithm')?.toLowerCase() != algorithm) return null;
    final key = _bytesOf(tag('decryption-key'));
    final nonce = _bytesOf(tag('decryption-nonce'));
    if (key == null || nonce == null) return null;
    if (!const [16, 24, 32].contains(key.length)) return null;
    final x = tag('x')?.toLowerCase();
    final dim = RegExp(r'^(\d+)x(\d+)$').firstMatch(tag('dim') ?? '');
    return ChatFile(
      url: url,
      mimeType: tag('file-type')?.toLowerCase() ?? 'application/octet-stream',
      key: key,
      nonce: nonce,
      sha256: x != null && _sha256Hex.hasMatch(x) ? x : null,
      fallbacks: [
        for (final tag in tags)
          if (tag.length > 1 && tag[0] == 'fallback' && _isWebUrl(tag[1]))
            tag[1],
      ],
      width: dim == null ? null : int.tryParse(dim[1]!),
      height: dim == null ? null : int.tryParse(dim[2]!),
      size: int.tryParse(tag('size') ?? ''),
    );
  }

  static bool _isWebUrl(String url) {
    final uri = Uri.tryParse(url);
    return uri != null &&
        uri.host.isNotEmpty &&
        (uri.isScheme('https') || uri.isScheme('http'));
  }

  /// The tags of the kind 15 that sends this file.
  List<List<String>> toTags() => [
    ['file-type', mimeType],
    ['encryption-algorithm', algorithm],
    ['decryption-key', hexOf(key)],
    ['decryption-nonce', hexOf(nonce)],
    if (sha256 case final sha256?) ['x', sha256],
    if (size case final size?) ['size', '$size'],
    if ((width, height) case (final width?, final height?))
      ['dim', '${width}x$height'],
    for (final fallback in fallbacks) ['fallback', fallback],
  ];
}

/// Where the file of a message is kept for the next devices of the user. It is
/// encrypted again, under another key: whoever sent it knows the hash of the
/// first, and could tell from the servers that the user kept it.
class FileCopy {
  /// The Blossom servers that took it.
  final List<String> servers;

  /// Of the encrypted file.
  final String sha256;
  final Uint8List key;
  final Uint8List nonce;

  /// The private key made to upload it.
  final String fileKey;

  const FileCopy({
    required this.servers,
    required this.sha256,
    required this.key,
    required this.nonce,
    required this.fileKey,
  });

  /// Where [server] serves it (BUD-01).
  String urlOn(String server) => '$server/$sha256';

  /// This copy once it is on [servers].
  FileCopy at(List<String> servers) => FileCopy(
    servers: servers,
    sha256: sha256,
    key: key,
    nonce: nonce,
    fileKey: fileKey,
  );

  /// The content of a [fileCopyOf] entry.
  String encode() => jsonEncode({
    'servers': servers,
    'x': sha256,
    'key': hexOf(key),
    'nonce': hexOf(nonce),
    'fileKey': fileKey,
  });

  static FileCopy? tryDecode(String? content) {
    if (settingsIn(content)
        case {
          'servers': final List servers,
          'x': final String x,
          'key': final String key,
          'nonce': final String nonce,
          'fileKey': final String fileKey,
        }
        when [x, key, fileKey].every(_sha256Hex.hasMatch) &&
            _hex.hasMatch(nonce)) {
      return FileCopy(
        servers: servers.whereType<String>().where(ChatFile._isWebUrl).toList(),
        sha256: x,
        key: _bytesOf(key)!,
        nonce: _bytesOf(nonce)!,
        fileKey: fileKey,
      );
    }
    return null;
  }
}

class ChatMessage {
  final Nip01Event rumor;
  final Set<String> participants;
  final String conversationId;

  /// When the message disappears, in seconds. Its wraps say it, never the
  /// rumor.
  final int? expiresAt;

  /// NIP-17: the name this message gives its conversation, empty when it
  /// takes the name away, null when it says nothing of it.
  final String? subject;

  /// What a kind 15 sends, null for a text and for a file iolite cannot open.
  final ChatFile? file;

  /// The id of the message this one answers, null when it answers none.
  final String? replyTo;

  /// The ids of the events this one cites. Flotilla answered a message that
  /// way, up to 1.16.0.
  final List<String> cited;

  /// See [timeOf].
  final int time;

  /// The message its sender saw last in the conversation, null when it does
  /// not say.
  final ({String id, int? at})? after;

  /// Whether iolite sent it and its sender saw nothing before it. One that was
  /// scheduled goes out on its own, whatever came meanwhile.
  final bool followsNothing;

  /// Whether the user wrote it to themselves alone.
  bool get isNote => participants.length == 1;

  ChatMessage._(this.rumor, this.participants, this.expiresAt)
    : conversationId = conversationIdOf(participants),
      time = timeOf(rumor),
      after = _afterIn(rumor),
      followsNothing =
          _afterIn(rumor) == null &&
          rumor.tags.any((tag) => tag.length > 1 && tag[0] == 'ms'),
      replyTo = _replyToIn(rumor),
      cited = _citedIn(rumor),
      file = rumor.kind == kFileMessageKind
          ? ChatFile.tryFromRumor(rumor)
          : null,
      subject = rumor.tags
          .where((tag) => tag.length > 1 && tag[0] == 'subject')
          .map((tag) => cleanSubject(tag[1]))
          .firstOrNull;

  factory ChatMessage.fromRumor(Nip01Event rumor, {int? expiresAt}) =>
      ChatMessage._(rumor, {
        rumor.pubkey,
        for (final tag in rumor.tags)
          if (tag.length > 1 && tag[0] == 'p') tag[1],
      }, expiresAt);

  String get id => rumor.id;
  String get sender => rumor.pubkey;
  int get createdAt => rumor.createdAt;
  String get content => rumor.content;

  /// Sent to name the conversation, with nothing to read.
  bool get onlyNames => subject != null && content.isEmpty;

  /// The content without the addresses of the event [id], for where that
  /// event shows in their place.
  String contentWithout(String? id) {
    if (id == null || !cited.contains(id)) return content;
    return content
        .replaceAllMapped(
          _eventAddress,
          (match) => _eventIdIn(match[0]!) == id ? '' : match[0]!,
        )
        .trim();
  }

  /// The address the content cites the event [id] by, as it is written.
  String? addressIn(String? id) => _eventAddress
      .allMatches(content)
      .map((match) => match[0]!)
      .where((address) => _eventIdIn(address) == id)
      .firstOrNull;
}

/// A NIP-25 kind 7 that came in a wrap, as NIP-17 allows.
class Reaction {
  final Nip01Event rumor;

  /// The id of the message it reacts to.
  final String target;

  Reaction._(this.rumor, this.target);

  /// Null for a rumor that names no message, or says more than a reaction
  /// does. NIP-25: the last `e` tag is the target.
  static Reaction? tryFromRumor(Nip01Event rumor) {
    final target = rumor.tags
        .where((tag) => tag.length > 1 && tag[0] == 'e')
        .map((tag) => tag[1])
        .lastOrNull;
    if (target == null || rumor.content.length > 64) return null;
    return Reaction._(rumor, target);
  }

  String get id => rumor.id;
  String get sender => rumor.pubkey;

  /// NIP-25: `+` or nothing is a like, `-` a dislike.
  String get emoji => switch (rumor.content.trim()) {
    '' || '+' => '👍',
    '-' => '👎',
    final emoji => emoji,
  };

  /// NIP-30: the image [emoji] stands for, when it is a `:shortcode:` the
  /// reaction gives one for.
  Uri? get image {
    final emoji = this.emoji;
    if (emoji.length < 3 || !emoji.startsWith(':') || !emoji.endsWith(':')) {
      return null;
    }
    return customEmojisOf(rumor)[emoji.substring(1, emoji.length - 1)];
  }
}

/// What iolite holds in memory of every message: enough to sort, count and
/// name the conversations without reading what each one says.
class MessageHeader {
  final String id;
  final String conversationId;
  final String sender;

  /// See [timeOf].
  final int time;

  /// See [ChatMessage.after].
  final String? after;
  final int? afterAt;

  /// See [ChatMessage.followsNothing].
  final bool followsNothing;

  /// See [ChatMessage.subject].
  final String? subject;

  /// See [ChatMessage.expiresAt].
  final int? expiresAt;

  /// Where it goes among the messages of its conversation, in milliseconds:
  /// its [time], or later, after the message it says it [after].
  int order;

  MessageHeader({
    required this.id,
    required this.conversationId,
    required this.sender,
    required this.time,
    this.after,
    this.afterAt,
    this.followsNothing = false,
    this.subject,
    this.expiresAt,
  }) : order = time;

  MessageHeader.of(ChatMessage message)
    : this(
        id: message.id,
        conversationId: message.conversationId,
        sender: message.sender,
        time: message.time,
        after: message.after?.id,
        afterAt: message.after?.at,
        followsNothing: message.followsNothing,
        subject: message.subject,
        expiresAt: message.expiresAt,
      );

  int get createdAt => time ~/ 1000;

  static const _nothing = '0';

  /// On one line, the subject last since it may hold spaces.
  String encode() {
    final followed = switch ((after, afterAt)) {
      (null, _) => followsNothing ? _nothing : '-',
      (final id?, null) => id,
      (final id?, final at?) => '$id:$at',
    };
    return '$conversationId $createdAt.${time % 1000} $sender $followed'
        '${subject == null ? '' : ' $subject'}';
  }

  /// [shared] holds one copy of the keys that every message repeats.
  static MessageHeader? tryDecode(
    String id,
    String line, {
    int? expiresAt,
    required Map<String, String> shared,
  }) {
    final dateAt = line.indexOf(' ') + 1;
    final senderAt = line.indexOf(' ', dateAt) + 1;
    if (dateAt == 0 || senderAt == 0) return null;
    final date = line.substring(dateAt, senderAt - 1);
    // a line written before the order had neither milliseconds nor after
    final dot = date.indexOf('.');
    final seconds = int.tryParse(dot < 0 ? date : date.substring(0, dot));
    final ms = dot < 0 ? 0 : int.tryParse(date.substring(dot + 1));
    if (seconds == null || ms == null) return null;
    var end = line.indexOf(' ', senderAt);
    final sender = line.substring(senderAt, end < 0 ? line.length : end);
    String? after;
    int? afterAt;
    var followsNothing = false;
    if (dot >= 0) {
      if (end < 0) return null;
      final followedAt = end + 1;
      end = line.indexOf(' ', followedAt);
      final followed = line.substring(followedAt, end < 0 ? line.length : end);
      if (followed == _nothing) {
        followsNothing = true;
      } else if (followed != '-') {
        final colon = followed.indexOf(':');
        after = colon < 0 ? followed : followed.substring(0, colon);
        afterAt = colon < 0
            ? null
            : int.tryParse(followed.substring(colon + 1));
      }
    }
    String share(String key) => shared.putIfAbsent(key, () => key);
    return MessageHeader(
      id: id,
      conversationId: share(line.substring(0, dateAt - 1)),
      sender: share(sender),
      time: seconds * 1000 + ms,
      after: after,
      afterAt: afterAt,
      followsNothing: followsNothing,
      subject: end < 0 ? null : share(line.substring(end + 1)),
      expiresAt: expiresAt,
    );
  }

  int compareTo(MessageHeader other) {
    final byOrder = order.compareTo(other.order);
    return byOrder != 0 ? byOrder : id.compareTo(other.id);
  }
}

class Conversation {
  final String id;
  final Set<String> participants;

  /// Those of all its messages, the oldest first.
  final List<MessageHeader> headers = [];

  /// The latest of its messages, as far back as they were read.
  final List<ChatMessage> messages = [];

  /// How many messages each member wrote.
  final Map<String, int> _writtenBy = {};

  /// Whether anyone ever wrote in it, even if nothing is left.
  bool get wasWritten => _wasWritten;
  var _wasWritten = false;

  /// Over that, an older message that comes in waits to be read.
  static const _readAtMost = 200;

  Conversation(this.id, this.participants);

  ChatMessage? get last => messages.lastOrNull;

  Iterable<String> get senders => _writtenBy.keys;

  bool get isWhole => messages.length == headers.length;

  /// Where the messages that were read start in [headers].
  int get readFrom => headers.length - messages.length;

  Set<String> othersThan(String me) {
    final others = participants.difference({me});
    return others.isEmpty ? {me} : others;
  }

  /// Adds a message, and says whether it is among those that were read.
  bool add(MessageHeader header, ChatMessage message) {
    _wasWritten = true;
    final from = readFrom;
    final index = lowerBound(
      headers,
      header,
      compare: (a, b) => a.compareTo(b),
    );
    headers.insert(index, header);
    _writtenBy.update(header.sender, (n) => n + 1, ifAbsent: () => 1);
    final isRead =
        index > from || index == from && messages.length < _readAtMost;
    if (isRead) messages.insert(index - from, message);
    return isRead;
  }

  /// Adds the headers the store had, around the messages that came meanwhile.
  void addHeaders(List<MessageHeader> stored) {
    if (stored.isNotEmpty) _wasWritten = true;
    headers
      ..addAll(stored)
      ..sort((a, b) => a.compareTo(b));
    for (final header in stored) {
      _writtenBy.update(header.sender, (n) => n + 1, ifAbsent: () => 1);
    }
    final read = {for (final message in messages) message.id: message};
    messages.clear();
    readBack(read);
  }

  /// Puts in front of [messages] those of [read] that come right before them,
  /// and gives them.
  List<ChatMessage> readBack(Map<String, ChatMessage> read) {
    final older = <ChatMessage>[];
    for (var at = readFrom - 1; at >= 0; at--) {
      final message = read[headers[at].id];
      if (message == null) break;
      older.add(message);
    }
    messages.insertAll(0, older.reversed);
    return older;
  }

  /// The ids of the messages that would join those read once [headers] are
  /// sorted again, as many being read as now.
  List<String> unreadOnceSorted() {
    final sorted = [...headers]..sort((a, b) => a.compareTo(b));
    final read = {for (final message in messages) message.id};
    return [
      for (final header in sorted.skip(sorted.length - messages.length))
        if (!read.contains(header.id)) header.id,
    ];
  }

  /// Sorts [headers] again once some moved. The latest are read, as many as
  /// before, from [messages] and [read]: as far as one is missing. Gives
  /// those that are not read any more.
  List<ChatMessage> resort(Map<String, ChatMessage> read) {
    final count = messages.length;
    final bodies = {
      for (final message in messages) message.id: message,
      ...read,
    };
    headers.sort((a, b) => a.compareTo(b));
    final latest = <ChatMessage>[];
    for (var at = headers.length - 1; at >= 0 && latest.length < count; at--) {
      final message = bodies.remove(headers[at].id);
      if (message == null) break;
      latest.add(message);
    }
    messages
      ..clear()
      ..addAll(latest.reversed);
    return bodies.values.toList();
  }

  void removeAll(Set<String> ids) {
    headers.removeWhere((header) {
      if (!ids.contains(header.id)) return false;
      final left = _writtenBy[header.sender]! - 1;
      left == 0
          ? _writtenBy.remove(header.sender)
          : _writtenBy[header.sender] = left;
      return true;
    });
    messages.removeWhere((message) => ids.contains(message.id));
  }
}

const _readMarkerPrefix = 'iolite:read:';
String readMarkerOf(String conversationId) =>
    '$_readMarkerPrefix$conversationId';
bool isReadMarker(String state) => state.startsWith(_readMarkerPrefix);

/// Up to where the [content] of a read marker says the user read, as
/// [MessageHeader.order] gives it. One written in seconds covers its whole
/// second.
int readUpToIn(String? content) {
  final at = int.tryParse(content ?? '') ?? 0;
  return at < _inSecondsBelow ? at * 1000 + 999 : at;
}

/// A time in seconds stays below it until the year 5138, one in milliseconds
/// is above it since 1973.
const _inSecondsBelow = 100000000000;

String draftOf(String conversationId) => 'iolite:draft:$conversationId';

/// The id of the message the draft answers.
String draftReplyOf(String conversationId) => 'iolite:reply:$conversationId';
String settingsOf(String conversationId) =>
    'iolite:conversation:$conversationId';
const kBlockedState = 'iolite:blocked';
const _personPrefix = 'iolite:person:';

/// What the user keeps about [pubkey], for themselves alone, read with
/// [settingsIn].
String personOf(String pubkey) => '$_personPrefix$pubkey';

/// Who the [personOf] entry [state] is about, null when it is another one.
String? pubkeyOfPerson(String state) => state.startsWith(_personPrefix)
    ? state.substring(_personPrefix.length)
    : null;

/// The name the user gave someone, in place of the one of their profile.
const kGivenName = 'name';

/// What the user wrote down about someone.
const kPersonNote = 'note';

/// The relays that may learn that the user writes to someone, by their urls.
const kOpenTo = 'openTo';

/// The relays that a decoded JSON array names.
Set<RelayUrl> relayUrlsIn(Object? urls) => {
  if (urls is List)
    for (final url in urls.whereType<String>()) ?RelayUrl.tryParse(url),
};

const _fileCopyPrefix = 'iolite:file:';

/// Where the file of the message [id] is kept, as [FileCopy.encode] says it.
String fileCopyOf(String id) => '$_fileCopyPrefix$id';

/// The message the [fileCopyOf] entry [state] is about, null when it is
/// another one.
String? messageOfFileCopy(String state) => state.startsWith(_fileCopyPrefix)
    ? state.substring(_fileCopyPrefix.length)
    : null;

/// The settings of the app, read with [settingsIn].
const kSettingsState = 'iolite:settings';

/// The setting of the app that lists the schedulers the user picked.
const kSchedulersSetting = 'schedulers';

/// The setting of a conversation that holds the seconds after which what the
/// user sends there disappears.
const kDisappearAfter = 'disappearAfter';

/// The setting that says the user takes part in a conversation where none of
/// their messages is left, or none ever was.
const kAccepted = 'accepted';

/// The setting that keeps a conversation at the top of the list.
const kPinned = 'pinned';

/// The setting that silences the notifications of a conversation: `true` for
/// good, or the time in seconds when they ring again.
const kMuted = 'muted';

/// The setting that takes a conversation out of the list: the
/// [MessageHeader.order] of its last message when the user archived it.
const kArchived = 'archived';

/// The settings in the content of a [settingsOf] entry, a JSON object.
Map<String, Object?> settingsIn(String? content) {
  if (content == null || content.isEmpty) return const {};
  final Object? decoded;
  try {
    decoded = jsonDecode(content);
  } on FormatException {
    return const {};
  }
  return decoded is Map<String, Object?> ? decoded : const {};
}

/// The pubkeys in the content of a [kBlockedState] entry, a JSON array.
Set<String> blockedOf(String? content) {
  if (content == null || content.isEmpty) return const {};
  final Object? decoded;
  try {
    decoded = jsonDecode(content);
  } on FormatException {
    return const {};
  }
  return decoded is List ? decoded.whereType<String>().toSet() : const {};
}

/// What one event says of a state.
typedef StateVersion = ({int createdAt, String content});

class StateEntry {
  final StateVersion version;

  /// The `d` tag that holds this state under each data key. The versions of
  /// one state share this map, so that each replaces the one before.
  final Map<String, String> dTags;

  /// The version under the `d` tag of a data key, for each one where it is not
  /// this one yet. Shared as [dTags] is.
  final Map<String, StateVersion> behind;

  StateEntry(this.version, {required this.dTags, required this.behind});

  int get createdAt => version.createdAt;
  String get content => version.content;

  /// What the `d` tag of [dataPubkey] holds.
  StateVersion heldBy(String dataPubkey) => behind[dataPubkey] ?? version;

  /// Takes in that [dataPubkey] holds [version] under [d].
  void holds(StateVersion version, String dataPubkey, String d) {
    dTags[dataPubkey] = d;
    if (version == this.version) {
      behind.remove(dataPubkey);
    } else {
      behind[dataPubkey] = version;
    }
  }

  /// This state once it is [version], which no `d` tag holds yet.
  StateEntry changedTo(StateVersion version) {
    for (final dataPubkey in dTags.keys) {
      behind.putIfAbsent(dataPubkey, () => this.version);
    }
    return StateEntry(version, dTags: dTags, behind: behind);
  }

  Map<String, Object?> toMap() => {
    ..._mapOf(version),
    'dTags': dTags,
    if (behind.isNotEmpty)
      'behind': {
        for (final MapEntry(:key, :value) in behind.entries) key: _mapOf(value),
      },
  };

  static StateEntry? fromMap(Map<String, Object?> map) {
    final version = _versionIn(map);
    if (version == null) return null;
    return StateEntry(
      version,
      dTags: {
        // absent from what iolite kept while state was in gift wraps
        if (map['dTags'] case final Map dTags) ...dTags.cast<String, String>(),
      },
      behind: {
        if (map['behind'] case final Map behind)
          for (final MapEntry(:key, :value) in behind.entries)
            key as String: ?_versionIn(value),
      },
    );
  }

  static Map<String, Object?> _mapOf(StateVersion version) => {
    'createdAt': version.createdAt,
    'content': version.content,
  };

  static StateVersion? _versionIn(Object? map) => switch (map) {
    {'createdAt': final int createdAt, 'content': final String content} => (
      createdAt: createdAt,
      content: content,
    ),
    _ => null,
  };
}
