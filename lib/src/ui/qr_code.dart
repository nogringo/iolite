import 'package:material_ui/material_ui.dart';
import 'package:qr/qr.dart';

import 'l10n.dart';

/// [data] as a QR code, black on white whatever the theme so that a camera
/// reads it.
class QrCodeView extends StatelessWidget {
  final String data;
  final double size;

  const QrCodeView({super.key, required this.data, this.size = 240});

  @override
  Widget build(BuildContext context) => Semantics(
    label: context.l10n.qrCode,
    image: true,
    child: Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(12),
      ),
      child: CustomPaint(
        painter: _QrCodePainter(
          QrImage(
            QrCode(
              payload: QrPayload.fromString(data),
              errorCorrectLevel: QrErrorCorrectLevel.low,
            ),
          ),
        ),
      ),
    ),
  );
}

class _QrCodePainter extends CustomPainter {
  // ISO/IEC 18004 requires a quiet zone of at least 4 modules.
  static const _quietZone = 4;

  final QrImage image;

  _QrCodePainter(this.image);

  @override
  void paint(Canvas canvas, Size size) {
    final count = image.moduleCount;
    final module = size.shortestSide / (count + 2 * _quietZone);
    final path = Path();
    for (var row = 0; row < count; row++) {
      for (var col = 0; col < count; col++) {
        if (image.isDark(row, col)) {
          path.addRect(
            Rect.fromLTWH(
              (col + _quietZone) * module,
              (row + _quietZone) * module,
              module,
              module,
            ),
          );
        }
      }
    }
    canvas.drawPath(path, Paint()..color = Colors.black);
  }

  @override
  bool shouldRepaint(_QrCodePainter oldDelegate) => oldDelegate.image != image;
}
