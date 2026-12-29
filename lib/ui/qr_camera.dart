import 'package:material_ui/material_ui.dart';
import 'package:mobile_scanner/mobile_scanner.dart';

class QrCamera extends StatefulWidget {
  const QrCamera({super.key, required this.onRead});
  final ValueChanged<String> onRead;

  @override
  State<QrCamera> createState() => _QrCameraState();
}

class _QrCameraState extends State<QrCamera> {
  final controller = MobileScannerController(formats: [BarcodeFormat.qrCode]);

  @override
  void dispose() {
    controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => MobileScanner(
    controller: controller,
    errorBuilder: (_, _) => const Center(
      child: Padding(
        padding: EdgeInsets.all(24),
        child: Text(
          'Camera unavailable. Choose a QR image or enter the device address.',
        ),
      ),
    ),
    onDetect: (capture) {
      for (final barcode in capture.barcodes) {
        if (barcode.format != BarcodeFormat.qrCode) continue;
        final value = barcode.rawValue;
        if (mounted && value != null) widget.onRead(value);
      }
    },
  );
}
