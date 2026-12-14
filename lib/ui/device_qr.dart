import 'package:material_ui/material_ui.dart';
import 'package:qr_flutter/qr_flutter.dart' show QrCode, QrErrorCorrectLevel;
import 'package:qr_flutter/qr_flutter.dart' as qr show QrImage;

/// Quiet zone around the code, in modules (the QR spec asks for four).
const qrQuietModules = 4;

/// A crisp, square QR code used everywhere Datadash shows one.
///
/// It always renders a fixed square with a white quiet zone, snaps each module
/// to whole physical pixels (fractional Windows display scales otherwise blur
/// or stripe the code), and uses error correction level M.
class DeviceQr extends StatelessWidget {
  const DeviceQr({
    super.key,
    required this.data,
    this.size = 220,
    this.semanticLabel = 'Pairing QR code',
  });

  final String data;
  final double size;
  final String semanticLabel;

  static ({String data, qr.QrImage image})? _cache;

  static qr.QrImage? _image(String data) {
    if (_cache case final cached? when cached.data == data) {
      return cached.image;
    }
    try {
      final image = qr.QrImage(
        QrCode.fromData(data: data, errorCorrectLevel: QrErrorCorrectLevel.M),
      );
      _cache = (data: data, image: image);
      return image;
    } catch (_) {
      return null;
    }
  }

  /// QR modules per side for [data], without the quiet zone (for tests).
  static int? moduleCount(String data) => _image(data)?.moduleCount;

  @override
  Widget build(BuildContext context) {
    final image = _image(data);
    final ratio = MediaQuery.maybeDevicePixelRatioOf(context) ?? 1;
    return Semantics(
      label: semanticLabel,
      image: true,
      child: SizedBox.square(
        dimension: size,
        child: image == null
            ? const ColoredBox(
                color: Colors.white,
                child: Center(
                  child: Icon(Icons.qr_code_2, color: Colors.black54),
                ),
              )
            : CustomPaint(painter: _QrPainter(image, ratio)),
      ),
    );
  }
}

class _QrPainter extends CustomPainter {
  _QrPainter(this.image, this.pixelRatio);

  final qr.QrImage image;
  final double pixelRatio;

  @override
  void paint(Canvas canvas, Size size) {
    final side = size.shortestSide;
    final background = Paint()..color = Colors.white;
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        Offset.zero & Size.square(side),
        Radius.circular(side * .04),
      ),
      background,
    );
    final count = image.moduleCount;
    final total = count + qrQuietModules * 2;
    // Whole physical pixels per module, so every module is the same size.
    final physical = (side * pixelRatio / total).floorToDouble();
    final module =
        (physical < 1 ? side * pixelRatio / total : physical) / pixelRatio;
    final drawn = module * count;
    final origin =
        (((side - drawn) / 2) * pixelRatio).roundToDouble() / pixelRatio;
    final path = Path();
    for (var y = 0; y < count; y++) {
      var x = 0;
      while (x < count) {
        if (!image.isDark(y, x)) {
          x++;
          continue;
        }
        final start = x;
        while (x < count && image.isDark(y, x)) {
          x++;
        }
        path.addRect(
          Rect.fromLTWH(
            origin + start * module,
            origin + y * module,
            (x - start) * module,
            module,
          ),
        );
      }
    }
    canvas.drawPath(
      path,
      Paint()
        ..color = Colors.black
        ..isAntiAlias = false,
    );
  }

  @override
  bool shouldRepaint(_QrPainter old) =>
      old.image != image || old.pixelRatio != pixelRatio;
}
