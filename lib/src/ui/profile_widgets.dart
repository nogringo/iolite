import 'package:material_ui/material_ui.dart';

import '../profiles.dart';

/// The picture of a profile, or its initial on a color of its pubkey.
class Avatar extends StatelessWidget {
  final Profiles profiles;
  final String pubkey;
  final double radius;

  const Avatar({
    super.key,
    required this.profiles,
    required this.pubkey,
    this.radius = 20,
  });

  @override
  Widget build(BuildContext context) => FutureBuilder(
    future: profiles.of(pubkey),
    builder: (context, snapshot) {
      final profile = snapshot.data;
      final hue = int.parse(pubkey.substring(0, 4), radix: 16) % 360;
      final picture = profile?.picture;
      final background = HSLColor.fromAHSL(
        1,
        hue.toDouble(),
        0.4,
        0.5,
      ).toColor();
      return CircleAvatar(
        radius: radius,
        backgroundColor: background,
        foregroundImage: picture == null ? null : NetworkImage(picture),
        // a picture that does not load leaves the initial
        onForegroundImageError: picture == null ? null : (_, _) {},
        // the name next to it is what a screen reader should say
        child: ExcludeSemantics(
          child: Text(
            (profile?.name ?? pubkey).characters.first.toUpperCase(),
            style: TextStyle(
              // whichever of the two keeps 4.5:1 on this hue
              color: background.computeLuminance() < 0.18
                  ? Colors.white
                  : Colors.black,
              fontSize: radius * 0.85,
            ),
          ),
        ),
      );
    },
  );
}

/// The name of a profile, or its shortened npub.
class ProfileName extends StatelessWidget {
  final Profiles profiles;
  final String pubkey;
  final TextStyle? style;

  const ProfileName({
    super.key,
    required this.profiles,
    required this.pubkey,
    this.style,
  });

  @override
  Widget build(BuildContext context) => FutureBuilder(
    future: profiles.of(pubkey),
    builder: (context, snapshot) => Text(
      snapshot.data?.name ?? shortNpub(pubkey),
      style: style,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
    ),
  );
}
