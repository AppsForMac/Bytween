// Compact QR payloads (v3).
//
// The v1 pairing QRs were base64 JSON (`relluvio:1:…`, `fileflow:receive:1:…`)
// of about 250–350 characters, which forces a dense, hard-to-scan QR. These
// payloads pack the same fields as bytes and encode them as short base64url,
// so a pairing QR stays under ~120 characters (QR version 6–7 at level M).
// Parsers accept both formats.

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'models.dart';

/// Device pairing QR (direct send): address, port, certificate pin, one-time
/// invite and expiry.
const compactPeerPrefix = 'ddp:';

/// Phone pickup QR shown by a computer: certificate pin, token and expiry.
const compactPickupPrefix = 'ddr:';

const _version = 1;

/// Name bytes kept in a QR. The full name comes from the device itself once
/// it is reached, so the QR only carries a short label.
const _peerNameBytes = 16;
const _pickupNameBytes = 20;

/// Upper bound for any compact payload, used to reject junk early.
const _maxCompactLength = 200;

bool isCompactPeerQr(String value) => value.startsWith(compactPeerPrefix);
bool isCompactPickupQr(String value) => value.startsWith(compactPickupPrefix);

/// Truncates [name] to at most [bytes] UTF-8 bytes on a character boundary.
String shortQrName(String name, [int bytes = _peerNameBytes]) {
  final trimmed = name.trim();
  if (utf8.encode(trimmed).length <= bytes) return trimmed;
  final buffer = StringBuffer();
  var used = 0;
  for (final rune in trimmed.runes) {
    final size = utf8.encode(String.fromCharCode(rune)).length;
    if (used + size > bytes) break;
    used += size;
    buffer.writeCharCode(rune);
  }
  return buffer.toString().trim();
}

List<int> _hex(String value) => [
  for (var i = 0; i < value.length; i += 2)
    int.parse(value.substring(i, i + 2), radix: 16),
];

String _toHex(List<int> bytes) =>
    bytes.map((byte) => byte.toRadixString(16).padLeft(2, '0')).join();

List<int> _token(String value) => base64Url.decode(base64Url.normalize(value));

String _encode(String prefix, BytesBuilder bytes) =>
    '$prefix${base64Url.encode(bytes.takeBytes()).replaceAll('=', '')}';

Uint8List _decode(String value, String prefix, FormatException invalid) {
  if (!value.startsWith(prefix) || value.length > _maxCompactLength) {
    throw invalid;
  }
  try {
    return base64Url.decode(
      base64Url.normalize(value.substring(prefix.length)),
    );
  } on FormatException {
    throw invalid;
  }
}

Uint8List _uint32(int value) =>
    (ByteData(4)..setUint32(0, value)).buffer.asUint8List();

/// Encodes a pairing QR for [peer], or null when it cannot be packed (for
/// example an IPv6 host or a non-standard invite).
String? compactPeerQr(Peer peer, DateTime expiry) {
  final invite = peer.invite;
  final address = InternetAddress.tryParse(peer.host);
  if (invite == null ||
      !isId(invite) ||
      address == null ||
      address.type != InternetAddressType.IPv4 ||
      !isPin(peer.pin)) {
    return null;
  }
  final token = _token(invite);
  if (token.length != 24) return null;
  final bytes = BytesBuilder()
    ..addByte(_version)
    ..add(address.rawAddress)
    ..add([peer.port >> 8, peer.port & 0xff])
    ..add(_hex(peer.pin))
    ..add(token)
    ..add(_uint32(expiry.millisecondsSinceEpoch ~/ 1000))
    ..add(utf8.encode(shortQrName(peer.name)));
  return _encode(compactPeerPrefix, bytes);
}

/// Parses a compact pairing QR. The returned peer carries the invite token.
Peer parseCompactPeerQr(String value, {DateTime? now}) {
  const invalid = FormatException('This is not a Datadash QR code');
  final bytes = _decode(value, compactPeerPrefix, invalid);
  // version, IPv4, port, pin, token, expiry
  const fixed = 1 + 4 + 2 + 32 + 24 + 4;
  if (bytes.length < fixed || bytes[0] != _version) throw invalid;
  final host = bytes.sublist(1, 5).join('.');
  final port = (bytes[5] << 8) | bytes[6];
  final pin = _toHex(bytes.sublist(7, 39));
  final invite = base64Url.encode(bytes.sublist(39, 63)).replaceAll('=', '');
  final expiry = ByteData.sublistView(bytes, 63, 67).getUint32(0);
  final String label;
  try {
    label = utf8.decode(bytes.sublist(fixed)).trim();
  } on FormatException {
    throw invalid;
  }
  final expires = DateTime.fromMillisecondsSinceEpoch(expiry * 1000);
  if (!expires.isAfter(now ?? DateTime.now())) {
    throw const FormatException('This QR code has expired');
  }
  if (host.startsWith('127.')) {
    throw const FormatException('This QR code uses a loopback address');
  }
  if (!isLocal(host) || port < 1 || !isPin(pin) || !isId(invite)) {
    throw invalid;
  }
  return Peer(
    label.isEmpty ? 'Datadash device' : label,
    host,
    port,
    pin,
    invite: invite,
  );
}

/// Encodes a phone pickup QR, or null when the token cannot be packed.
String? compactPickupQr({
  required String name,
  required String pin,
  required String token,
  required DateTime expires,
}) {
  if (!isPin(pin) || !isId(token)) return null;
  final raw = _token(token);
  if (raw.length != 24) return null;
  final bytes = BytesBuilder()
    ..addByte(_version)
    ..add(_hex(pin))
    ..add(raw)
    ..add(_uint32(expires.millisecondsSinceEpoch ~/ 1000))
    ..add(utf8.encode(shortQrName(name, _pickupNameBytes)));
  return _encode(compactPickupPrefix, bytes);
}

/// Decodes a phone pickup QR into its raw fields. Validation of the expiry is
/// left to the caller so it can keep its own messages.
({String name, String pin, String token, int expires}) parseCompactPickupQr(
  String value,
) {
  const invalid = FormatException('This is not a Datadash receive QR.');
  final bytes = _decode(value, compactPickupPrefix, invalid);
  const fixed = 1 + 32 + 24 + 4;
  if (bytes.length < fixed || bytes[0] != _version) throw invalid;
  final String label;
  try {
    label = utf8.decode(bytes.sublist(fixed)).trim();
  } on FormatException {
    throw invalid;
  }
  return (
    name: label.isEmpty ? 'Computer' : label,
    pin: _toHex(bytes.sublist(1, 33)),
    token: base64Url.encode(bytes.sublist(33, 57)).replaceAll('=', ''),
    expires: ByteData.sublistView(bytes, 57, 61).getUint32(0) * 1000,
  );
}
