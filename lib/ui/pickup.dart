import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../core/models.dart';
import '../core/pickup.dart';
import '../core/sender.dart';
import 'device_qr.dart';
import 'theme.dart';

Future<Peer?> approvePickup(BuildContext context, PickupInvitation invitation) {
  var verified = false;
  final qr = invitation.qr;
  return showDialog<Peer>(
    context: context,
    builder: (context) => FutureBuilder<Peer>(
      future: invitation.request,
      builder: (context, snapshot) {
        final peer = snapshot.data;
        if (qr != null && peer != null && !verified) {
          verified = true;
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (context.mounted && ModalRoute.of(context)?.isCurrent == true) {
              Navigator.pop(context, peer);
            }
          });
        }
        return AlertDialog(
          title: Text(
            qr != null
                ? 'Connecting to ${qr.name}'
                : peer == null
                ? 'Send to computer'
                : 'Connect to ${peer.name}?',
          ),
          content: qr != null && peer != null
              ? const Text('Computer verified. Preparing your transfer…')
              : peer != null
              ? Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text(
                      'Check that this verification code matches the one on the computer.',
                    ),
                    const SizedBox(height: 12),
                    SelectableText(
                      peer.code,
                      style: TextStyle(color: context.palette.teal),
                    ),
                    const SizedBox(height: 8),
                    const Text('Datadash encrypts this transfer.'),
                  ],
                )
              : snapshot.hasError
              ? Text(
                  snapshot.error is TimeoutException
                      ? 'The connection timed out. If this is guest Wi-Fi, try a personal hotspot and scan a fresh QR.'
                      : userError(snapshot.error!),
                )
              : Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      qr == null
                          ? 'On the computer, open Datadash → My QR → Enter phone code.'
                          : 'Looking for the computer. If it doesn’t connect, choose Enter phone code under the computer’s QR and enter this code.',
                    ),
                    const SizedBox(height: 12),
                    SelectableText(
                      invitation.code.value,
                      style: TextStyle(
                        color: context.palette.teal,
                        fontSize: 18,
                      ),
                    ),
                    const SizedBox(height: 8),
                    const Text(
                      'Keep this screen open. The code expires in two minutes.',
                    ),
                  ],
                ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: Text(snapshot.hasError ? 'Close' : 'Cancel'),
            ),
            if (peer != null && qr == null)
              FilledButton(
                onPressed: () => Navigator.pop(context, peer),
                child: const Text('Codes match'),
              )
            else if (peer == null && !snapshot.hasError)
              TextButton(
                onPressed: () => Clipboard.setData(
                  ClipboardData(text: invitation.code.value),
                ),
                child: const Text('Copy code'),
              ),
          ],
        );
      },
    ),
  );
}

Future<PickupCode?> showReceiveQr(
  BuildContext context,
  PickupQr ticket,
  Future<PickupCode?> discovery,
) {
  var enteringCode = false;
  var done = false;
  var digits = '';
  String? error;
  return showDialog<PickupCode>(
    context: context,
    builder: (context) => StatefulBuilder(
      builder: (context, setState) => FutureBuilder<PickupCode?>(
        future: discovery,
        builder: (context, snapshot) {
          void connect(PickupCode code) {
            if (done ||
                !context.mounted ||
                ModalRoute.of(context)?.isCurrent != true) {
              return;
            }
            done = true;
            Navigator.pop(context, code);
          }

          void submitCode() {
            try {
              connect(PickupCode.parse(digits));
            } on FormatException catch (exception) {
              setState(() => error = exception.message);
            }
          }

          if (snapshot.data case final match?) {
            WidgetsBinding.instance.addPostFrameCallback((_) => connect(match));
          }
          return AlertDialog(
            title: const Text('Scan to receive'),
            content: SizedBox(
              width: 360,
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Text(
                      'On your phone, add files or text in Datadash, then tap Scan QR.',
                    ),
                    const SizedBox(height: 16),
                    if (!enteringCode) ...[
                      DeviceQr(
                        data: ticket.value,
                        size: 240,
                        semanticLabel: 'Receive QR code',
                      ),
                      const SizedBox(height: 12),
                      Text(
                        snapshot.hasError
                            ? 'Automatic discovery is unavailable. Try the code shown on the phone. If guest Wi-Fi keeps devices apart, use a personal hotspot.'
                            : 'Waiting for your phone… This QR expires in two minutes.',
                      ),
                    ] else
                      TextField(
                        autofocus: true,
                        autocorrect: false,
                        onChanged: (value) => digits = value,
                        onSubmitted: (_) => submitCode(),
                        decoration: InputDecoration(
                          labelText: 'Code shown on your phone',
                          errorText: error,
                        ),
                      ),
                  ],
                ),
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context),
                child: const Text('Close'),
              ),
              if (enteringCode)
                FilledButton(
                  onPressed: submitCode,
                  child: const Text('Connect'),
                )
              else
                TextButton(
                  onPressed: () => setState(() => enteringCode = true),
                  child: const Text('Enter phone code'),
                ),
            ],
          );
        },
      ),
    ),
  );
}

Future<PickupCode?> enterPickupCode(BuildContext context) async {
  var code = '';
  final value = await showDialog<String>(
    context: context,
    builder: (context) => AlertDialog(
      title: const Text('Enter phone code'),
      content: SizedBox(
        width: 360,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Text(
              'On the phone, add what you want to share and tap Send to computer with a code.',
            ),
            const SizedBox(height: 12),
            TextField(
              autofocus: true,
              autocorrect: false,
              textCapitalization: TextCapitalization.characters,
              decoration: const InputDecoration(labelText: 'Connection code'),
              onChanged: (value) => code = value,
              onSubmitted: (value) => Navigator.pop(context, value),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(context, code),
          child: const Text('Connect'),
        ),
      ],
    ),
  );
  return value == null ? null : PickupCode.parse(value);
}
