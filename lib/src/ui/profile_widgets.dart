import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

import '../chat/chat_service.dart';
import '../mentions.dart';
import '../profiles.dart';
import 'l10n.dart';

/// A color of [seed], which is hexadecimal, and the one that reads on it.
(Color, Color) _colorsOf(String seed) {
  final hue = int.parse(seed.substring(0, 4), radix: 16) % 360;
  final background = HSLColor.fromAHSL(1, hue.toDouble(), 0.4, 0.5).toColor();
  // whichever of the two keeps 4.5:1 on this hue
  final foreground = background.computeLuminance() < 0.18
      ? Colors.white
      : Colors.black;
  return (background, foreground);
}

/// The picture of a profile, or its initial on a color of its pubkey.
class Avatar extends StatelessWidget {
  final Profiles profiles;
  final String pubkey;
  final double radius;

  /// Tells the strangers, whose picture is not loaded: its server would learn
  /// who looks. Null where none can show.
  final ChatService? chat;

  const Avatar({
    super.key,
    required this.profiles,
    required this.pubkey,
    this.radius = 20,
    this.chat,
  });

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: profiles,
    builder: (context, _) => FutureBuilder(
      // or it would keep the profile of the last account for a moment
      key: ValueKey(pubkey),
      initialData: profiles.known(pubkey),
      future: profiles.of(pubkey),
      builder: (context, _) {
        final profile = profiles.known(pubkey);
        final picture = chat?.isStranger(pubkey) ?? false
            ? null
            : profile?.picture;
        return AvatarCircle(
          pubkey: pubkey,
          name: profile?.name,
          picture: picture == null ? null : profiles.pictureAt(picture),
          radius: radius,
        );
      },
    ),
  );
}

/// [picture], or the initial of [name] on a color of [pubkey].
class AvatarCircle extends StatelessWidget {
  final String pubkey;
  final String? name;
  final ImageProvider? picture;
  final double radius;

  const AvatarCircle({
    super.key,
    required this.pubkey,
    required this.name,
    required this.picture,
    this.radius = 20,
  });

  @override
  Widget build(BuildContext context) {
    final name = this.name;
    final (background, foreground) = _colorsOf(pubkey);
    return CircleAvatar(
      radius: radius,
      backgroundColor: background,
      foregroundImage: picture,
      // a picture that does not load leaves the initial
      onForegroundImageError: picture == null ? null : (_, _) {},
      // the name next to it is what a screen reader should say
      child: ExcludeSemantics(
        child: name == null
            // the first character of a pubkey would say nothing
            ? Icon(Icons.person, size: radius * 1.1, color: foreground)
            : Text(
                name.characters.first.toUpperCase(),
                style: TextStyle(color: foreground, fontSize: radius * 0.85),
              ),
      ),
    );
  }
}

/// The avatar of the other in a conversation, or the sign of a group on a
/// color of its id.
class ConversationAvatar extends StatelessWidget {
  final ChatService chat;
  final Profiles profiles;
  final String conversationId;
  final List<String> others;
  final double radius;

  const ConversationAvatar({
    super.key,
    required this.chat,
    required this.profiles,
    required this.conversationId,
    required this.others,
    this.radius = 20,
  });

  @override
  Widget build(BuildContext context) {
    if (others.length == 1) {
      return Avatar(
        chat: chat,
        profiles: profiles,
        pubkey: others.single,
        radius: radius,
      );
    }
    final (background, foreground) = _colorsOf(conversationId);
    return CircleAvatar(
      radius: radius,
      backgroundColor: background,
      child: Icon(Icons.group, size: radius * 1.1, color: foreground),
    );
  }
}

/// The name of a profile, or its shortened npub.
class ProfileName extends StatelessWidget {
  final Profiles profiles;
  final String pubkey;
  final TextStyle? style;
  final int maxLines;

  /// What is said of the name, which is shown alone when null.
  final String Function(String name)? sentence;

  const ProfileName({
    super.key,
    required this.profiles,
    required this.pubkey,
    this.style,
    this.maxLines = 1,
    this.sentence,
  });

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: profiles,
    builder: (context, _) => FutureBuilder(
      key: ValueKey(pubkey),
      initialData: profiles.known(pubkey),
      future: profiles.of(pubkey),
      builder: (context, _) {
        final name = profiles.nameOf(pubkey);
        return Text(
          sentence?.call(name) ?? name,
          style: style,
          maxLines: maxLines,
          overflow: TextOverflow.ellipsis,
        );
      },
    ),
  );
}

/// The name of a group, or the names of the others. The notes to oneself have
/// a name of their own.
class ConversationTitle extends StatelessWidget {
  final ChatService chat;
  final Profiles profiles;
  final List<String> others;
  final String? subject;
  final TextStyle? style;

  const ConversationTitle({
    super.key,
    required this.chat,
    required this.profiles,
    required this.others,
    this.subject,
    this.style,
  });

  @override
  Widget build(BuildContext context) => Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      if (subject ??
              (others.contains(chat.me) ? context.l10n.notesToYourself : null)
          case final title?)
        Flexible(
          child: Text(
            title,
            style: style,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
        )
      else ...[
        for (final (index, pubkey) in others.take(3).indexed) ...[
          if (index > 0) Text(', ', style: style),
          Flexible(
            child: ProfileName(
              profiles: profiles,
              pubkey: pubkey,
              style: style,
            ),
          ),
        ],
        if (others.length > 3) Text(' +${others.length - 3}', style: style),
      ],
    ],
  );
}

/// The names of [pubkeys] in a sentence, once they are read.
class Names extends StatelessWidget {
  final Profiles profiles;
  final Iterable<String> pubkeys;
  final Widget Function(String names) builder;

  const Names({
    super.key,
    required this.profiles,
    required this.pubkeys,
    required this.builder,
  });

  @override
  Widget build(BuildContext context) => FutureBuilder(
    future: Future.wait(pubkeys.map(profiles.of)),
    builder: (context, _) => builder(
      [for (final pubkey in pubkeys) profiles.nameOf(pubkey)].join(', '),
    ),
  );
}

/// What shows [texts], built again once the names of the people they mention
/// are read. Only the indexers are asked: who wrote picked these people, whose
/// relays would learn when the message is read.
class MentionedNames extends StatefulWidget {
  final Profiles profiles;
  final List<String> texts;
  final Widget Function(BuildContext context, bool areRead) builder;

  const MentionedNames({
    super.key,
    required this.profiles,
    required this.texts,
    required this.builder,
  });

  @override
  State<MentionedNames> createState() => _MentionedNamesState();
}

class _MentionedNamesState extends State<MentionedNames> {
  var _people = const <String>{};
  Future<void>? _reading;

  @override
  void initState() {
    super.initState();
    _read();
  }

  @override
  void didUpdateWidget(MentionedNames oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!listEquals(widget.texts, oldWidget.texts)) _read();
  }

  void _read() {
    final people = {
      for (final text in widget.texts)
        for (final mention in mentionsIn(text)) mention.pubkey,
    };
    if (setEquals(people, _people)) return;
    _people = people;
    _reading = people.isEmpty ? null : widget.profiles.readMeanwhile(people);
  }

  @override
  Widget build(BuildContext context) => FutureBuilder(
    future: _reading,
    builder: (context, reading) => ListenableBuilder(
      listenable: Listenable.merge([if (_people.isNotEmpty) widget.profiles]),
      builder: (context, _) => widget.builder(
        context,
        reading.connectionState != ConnectionState.waiting,
      ),
    ),
  );
}
