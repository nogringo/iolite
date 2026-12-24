import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:dostr_blossom/dostr_blossom.dart';
import 'package:dostr_core/dostr_core.dart';
import 'package:dostr_fetchers/dostr_fetchers.dart';
import 'package:dostr_publish_queue/dostr_publish_queue.dart';
import 'package:dostr_url_set/dostr_url_set.dart';

import 'blossom_uploads.dart';
import 'config.dart';
import 'profiles.dart';
import 'storage/asked_files.dart';

/// No relay answered, so what the profile says is unknown.
class ProfileNotReadException implements Exception {
  /// What each relay did, in English.
  final String reason;

  const ProfileNotReadException(this.reason);

  @override
  String toString() => 'ProfileNotReadException: $reason';
}

/// No Blossom server took the picture.
class PictureNotUploadedException implements Exception {
  /// What the servers answered, in English.
  final String details;

  const PictureNotUploadedException(this.details);

  @override
  String toString() => 'PictureNotUploadedException: $details';
}

/// The content of a kind 0 that says what [content] says, under another name
/// and another picture. The fields iolite does not show are kept as they
/// are.
///
/// [name] goes to `display_name` when [content] has one, since it is the one
/// shown, and to `name` otherwise. An empty [name] removes both. [picture]
/// replaces the picture, [removePicture] removes it, and without them it
/// stays.
String editedProfileContent(
  String? content, {
  required String name,
  String? picture,
  bool removePicture = false,
}) {
  final fields = <String, Object?>{};
  if (content != null) {
    try {
      if (jsonDecode(content) case final Map<String, dynamic> json) {
        fields.addAll(json);
      }
    } on FormatException {
      // a content that says nothing is rewritten
    }
  }
  final shown = switch (fields['display_name']) {
    final String value when value.trim().isNotEmpty => 'display_name',
    _ => 'name',
  };
  if (name.isEmpty) {
    fields
      ..remove('display_name')
      ..remove('name');
  } else {
    fields[shown] = name;
  }
  if (picture != null) {
    fields['picture'] = picture;
  } else if (removePicture) {
    fields.remove('picture');
  }
  return jsonEncode(fields);
}

/// Reads the profile (kind 0) of the identity and rewrites it. The identity
/// signs it, and the upload of its picture: both are public and its own.
class ProfileEditor {
  final NostrSigner identity;

  /// Asks the relays each time: a kind 0 is replaced whole, so the one
  /// rewritten must be the latest.
  final MetadataFetcher fetcher;
  final PublishQueue queue;
  final Blossom blossom;
  final BlossomServersFetcher blossomServers;
  final Profiles profiles;
  final AskedFiles asked;

  /// Where the picture goes when the identity lists no Blossom server.
  final List<String> defaultFileServers;

  /// Where clients look for a profile, besides the write relays of its
  /// author.
  final List<String> indexers;

  Nip01Event? _published;

  ProfileEditor({
    required this.identity,
    required this.fetcher,
    required this.queue,
    required this.blossom,
    required this.blossomServers,
    required this.profiles,
    required this.asked,
    this.defaultFileServers = defaultBlossomServers,
    List<String>? indexers,
  }) : indexers = indexers ?? defaultIndexerRelays;

  String get me => identity.publicKey;

  /// The kind 0 of the identity, null when it has none.
  ///
  /// Throws a [ProfileNotReadException] when no relay answered: rewriting
  /// the profile then would erase what it says.
  Future<Nip01Event?> read() async {
    final published = _published;
    switch (await fetcher.lookup(me)) {
      case EventFound(:final event):
        // a relay may not hold yet what this device published
        return published != null && published.createdAt > event.createdAt
            ? published
            : event;
      case EventNotFound():
        return published;
      case EventUnavailable(:final reason):
        if (published != null) return published;
        throw ProfileNotReadException(reason);
    }
  }

  /// Publishes [current], what [read] gave, under [name] and with [picture],
  /// a PNG that is uploaded first, or without a picture when
  /// [removePicture]. See [editedProfileContent].
  ///
  /// One signature of the identity, and one more for the upload. Throws a
  /// [PictureNotUploadedException] when no server takes the picture, and
  /// nothing is published then.
  Future<void> save({
    required Nip01Event? current,
    required String name,
    Uint8List? picture,
    bool removePicture = false,
  }) async {
    final url = picture == null ? null : await _upload(picture);
    final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final event = await identity.sign(
      Nip01Event(
        pubkey: me,
        kind: 0,
        tags: current?.tags ?? const [],
        content: editedProfileContent(
          current?.content,
          name: name,
          picture: url,
          removePicture: removePicture,
        ),
        // a relay keeps the newer of two versions
        createdAt: max(now, (current?.createdAt ?? 0) + 1),
      ),
    );
    await queue.publish(
      event,
      relaySet: UrlSet.union([UrlSet.outbox(me), UrlSet.explicit(indexers)]),
      account: me,
    );
    _published = event;
    profiles.show(event);
  }

  Future<String> _upload(Uint8List png) async {
    final hash = sha256.convert(png).toString();
    final List<BlobUploadResult> results;
    try {
      results = await blossom
          .uploadBlob(
            data: png,
            serverUrls: await blossomServersFor(
              blossomServers,
              me,
              fallback: defaultFileServers,
            ),
            contentType: 'image/png',
            auth: AuthPolicy.require(identity),
            precomputedSha256: hash,
          )
          .done;
    } on Exception catch (e) {
      throw PictureNotUploadedException('$e');
    }
    final urls = uploadedUrls(results, hash);
    if (urls.isEmpty) {
      throw PictureNotUploadedException(uploadRefusals(results));
    }
    return urls.first;
  }
}
