import 'package:flutter_zxing/scanner.dart';
import 'package:material_ui/material_ui.dart';

import '../profiles.dart';
import 'form_widgets.dart';
import 'l10n.dart';
import 'window_header.dart';

/// Reads the QR code of someone with the camera. Their pubkey, or null when
/// the user gave up.
Future<String?> scanPubkey(BuildContext context) => Navigator.of(context).push(
  MaterialPageRoute<String>(
    fullscreenDialog: true,
    builder: (_) => const ScanScreen(),
  ),
);

class ScanScreen extends StatefulWidget {
  const ScanScreen({super.key});

  @override
  State<ScanScreen> createState() => _ScanScreenState();
}

class _ScanScreenState extends State<ScanScreen> {
  final _camera = ScannerController(
    formats: {BarcodeFormat.qrCode},
    scanWindow: const ScanWindow.full(),
    maxBarcodes: null,
  );
  var _namesNobody = false;

  @override
  void dispose() {
    _camera.dispose();
    super.dispose();
  }

  void _onDetect(BarcodeCapture capture) {
    if (!mounted || ModalRoute.of(context)?.isCurrent != true) return;
    final pubkey = capture.barcodes
        .map((code) => pubkeyIn(code.text))
        .nonNulls
        .firstOrNull;
    if (pubkey != null) return Navigator.of(context).pop(pubkey);
    if (!_namesNobody) setState(() => _namesNobody = true);
  }

  Widget _failure(BuildContext context, ScannerException error) {
    final l10n = context.l10n;
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(24),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 360),
          child: Column(
            children: [
              ErrorText(switch (error) {
                CameraPermissionException() => l10n.cameraRefused,
                _ => l10n.cameraFailed(error.message),
              }),
              const SizedBox(height: 16),
              FilledButton.tonal(
                onPressed: _camera.start,
                child: Text(l10n.tryAgain),
              ),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return Scaffold(
      appBar: WindowHeader(child: AppBar(title: Text(l10n.scanQrCode))),
      body: SafeArea(
        child: Column(
          children: [
            Expanded(
              child: BarcodeScanner(
                controller: _camera,
                onDetect: _onDetect,
                overlayBuilder: (_, _) => const SizedBox.shrink(),
                errorBuilder: _failure,
                placeholderBuilder: (context) => Center(
                  child: CircularProgressIndicator(
                    semanticsLabel: l10n.working,
                  ),
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.all(16),
              child: _namesNobody
                  ? ErrorText(l10n.codeNamesNobody)
                  : Text(l10n.scanHelper, textAlign: TextAlign.center),
            ),
          ],
        ),
      ),
    );
  }
}
