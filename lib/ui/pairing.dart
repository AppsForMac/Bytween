import 'dart:io';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:image/image.dart' as img;
import 'package:mobile_scanner/mobile_scanner.dart';
import 'package:zxing2/qrcode.dart' hide BarcodeFormat;

import '../core/models.dart';
import '../core/pickup.dart';
import '../core/receiver.dart';
import '../core/sender.dart';

Future<Peer?> manualPeer(BuildContext context) async {
  final parts = await showDialog<(String, int)>(
    context: context,
    builder: (_) => const _AddressDialog(),
  );
  if (parts == null) return null;
  return probePeer(parts.$1, parts.$2);
}

class _AddressDialog extends StatefulWidget {
  const _AddressDialog();

  @override
  State<_AddressDialog> createState() => _AddressDialogState();
}

class _AddressDialogState extends State<_AddressDialog> {
  final address = TextEditingController();
  final port = TextEditingController(text: '$defaultPort');
  String? error;

  @override
  void dispose() {
    address.dispose();
    port.dispose();
    super.dispose();
  }

  void submit() {
    final host = address.text.trim();
    final value = int.tryParse(port.text.trim());
    if (!isLocal(host) ||
        host.startsWith('127.') ||
        value == null ||
        value < 1 ||
        value > 65535) {
      setState(
        () => error =
            'Use the local address and port shown on the receiving device.',
      );
      return;
    }
    Navigator.pop(context, (host, value));
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('Enter device address'),
    content: SizedBox(
      width: 340,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          TextField(
            controller: address,
            autofocus: true,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            decoration: InputDecoration(
              labelText: 'IPv4 address',
              hintText: '192.168.1.40',
              errorText: error,
              errorMaxLines: 3,
            ),
          ),
          const SizedBox(height: 12),
          TextField(
            controller: port,
            keyboardType: TextInputType.number,
            decoration: const InputDecoration(labelText: 'Port'),
            onSubmitted: (_) => submit(),
          ),
        ],
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('Cancel'),
      ),
      FilledButton(onPressed: submit, child: const Text('Find device')),
    ],
  );
}

bool get qrUsesImage => Platform.isWindows || Platform.isLinux;

Future<Peer?> scanPeer(BuildContext context) async {
  final value = await _scanQr(context, Peer.parseQr);
  return value == null ? null : Peer.parseQr(value);
}

Future<String?> scanSendQr(BuildContext context) => _scanQr(context, (value) {
  if (PickupQr.matches(value)) {
    PickupQr.parse(value);
  } else {
    Peer.parseQr(value);
  }
});

Future<String?> scanReceiveInvitation(BuildContext context) =>
    _scanQr(context, PickupQr.parse);

Future<String?> _scanQr(
  BuildContext context,
  void Function(String) validate,
) async {
  if (!qrUsesImage) {
    return Navigator.push<String>(
      context,
      MaterialPageRoute(builder: (_) => _CameraScanner(validate: validate)),
    );
  }
  final value = await _selectQrImage();
  if (value != null) validate(value);
  return value;
}

Future<String?> _selectQrImage() async {
  final file = await openFile(
    acceptedTypeGroups: const [
      XTypeGroup(
        label: 'QR image',
        extensions: ['png', 'jpg', 'jpeg', 'webp'],
        uniformTypeIdentifiers: ['public.image'],
      ),
    ],
  );
  if (file == null) return null;
  if (await file.length() > 15 * 1024 * 1024) {
    throw const TransferException('Choose a QR image smaller than 15 MB.');
  }
  return compute(_decodeQrImage, await file.readAsBytes());
}

String _decodeQrImage(Uint8List bytes) {
  try {
    final image = img.decodeImage(bytes);
    if (image == null) throw const FormatException();
    final resized = image.width > 1600 || image.height > 1600
        ? img.copyResize(
            image,
            width: image.width >= image.height ? 1600 : null,
            height: image.height > image.width ? 1600 : null,
          )
        : image;
    final rgba = resized
        .convert(numChannels: 4)
        .getBytes(order: img.ChannelOrder.rgba);
    final source = RGBLuminanceSource(
      resized.width,
      resized.height,
      rgba.buffer.asInt32List(rgba.offsetInBytes, rgba.lengthInBytes ~/ 4),
    );
    return QRCodeReader().decode(BinaryBitmap(HybridBinarizer(source))).text;
  } catch (_) {
    throw const FormatException('No readable QR code was found in this image.');
  }
}

class _CameraScanner extends StatefulWidget {
  const _CameraScanner({required this.validate});

  final void Function(String) validate;
  @override
  State<_CameraScanner> createState() => _CameraScannerState();
}

class _CameraScannerState extends State<_CameraScanner> {
  final controller = MobileScannerController(formats: [BarcodeFormat.qrCode]);
  bool done = false;
  String? message;

  @override
  void dispose() {
    controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: const Text('Scan device QR'),
      actions: [
        TextButton.icon(
          icon: const Icon(Icons.image_outlined),
          label: const Text('From image'),
          onPressed: () async {
            try {
              final value = await _selectQrImage();
              if (value != null && context.mounted) {
                widget.validate(value);
                done = true;
                Navigator.pop(context, value);
              }
            } catch (e) {
              if (mounted) setState(() => message = userError(e));
            }
          },
        ),
      ],
    ),
    body: Stack(
      fit: StackFit.expand,
      children: [
        MobileScanner(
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
            if (done) return;
            for (final barcode in capture.barcodes) {
              final value = barcode.rawValue;
              if (value == null) continue;
              try {
                widget.validate(value);
                done = true;
                Navigator.pop(context, value);
                return;
              } catch (e) {
                setState(() => message = userError(e));
              }
            }
          },
        ),
        IgnorePointer(
          child: Center(
            child: Container(
              width: 220,
              height: 220,
              decoration: BoxDecoration(
                border: Border.all(color: Colors.white, width: 2),
                borderRadius: BorderRadius.circular(18),
              ),
            ),
          ),
        ),
        Align(
          alignment: Alignment.bottomCenter,
          child: SafeArea(
            child: Padding(
              padding: const EdgeInsets.all(20),
              child: Text(
                message ??
                    'Align the receiving device’s QR code within the frame.',
                style: const TextStyle(
                  color: Colors.white,
                  backgroundColor: Colors.black,
                ),
                textAlign: TextAlign.center,
              ),
            ),
          ),
        ),
      ],
    ),
  );
}
