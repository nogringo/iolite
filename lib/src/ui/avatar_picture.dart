import 'dart:math';
import 'dart:typed_data';
import 'dart:ui' as ui;

/// The side of a profile picture, in pixels.
const kAvatarSide = 400;

/// The middle of the image in [bytes] as a square PNG of at most
/// [kAvatarSide] pixels a side. Null when this device does not decode
/// [bytes].
///
/// It is drawn again, turned the way its camera says, so nothing a camera
/// wrote next to the pixels goes out: a profile picture is public, and a
/// photo may say where it was taken.
Future<Uint8List?> avatarPictureOf(Uint8List bytes) async {
  final ui.Image image;
  try {
    final codec = await ui.instantiateImageCodec(bytes);
    image = (await codec.getNextFrame()).image;
    codec.dispose();
  } catch (_) {
    return null;
  }
  final cut = min(image.width, image.height).toDouble();
  final side = min(cut, kAvatarSide.toDouble());
  final recorder = ui.PictureRecorder();
  ui.Canvas(recorder).drawImageRect(
    image,
    ui.Rect.fromLTWH(
      (image.width - cut) / 2,
      (image.height - cut) / 2,
      cut,
      cut,
    ),
    ui.Rect.fromLTWH(0, 0, side, side),
    // averages the pixels it drops, where high would skip them
    ui.Paint()..filterQuality = ui.FilterQuality.medium,
  );
  final picture = recorder.endRecording();
  final square = await picture.toImage(side.toInt(), side.toInt());
  final png = await square.toByteData(format: ui.ImageByteFormat.png);
  image.dispose();
  picture.dispose();
  square.dispose();
  return png?.buffer.asUint8List();
}
