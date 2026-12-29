import 'dart:convert';

import 'identity.dart';
import 'models.dart';
import 'verification.dart';

enum Presence { online, away, offline }

const chatLimit = 4000;
const chatKind = 'chat-v1';
const chatFileKind = 'chat-files-v1';

bool validChatText(String value) =>
    value.length <= chatLimit &&
    value.trim().isNotEmpty &&
    !RegExp(r'[\x00-\x08\x0b-\x1f\x7f]').hasMatch(value);

/// Single-use challenges avoid replay without depending on synchronized clocks.
/// Only the pinned receiver returns presence, after the caller proves identity.
class ChatInbox {
  ChatInbox(this.identity, this.allowed, this.deliver);
  final Identity identity;
  final bool Function(String pin) allowed;
  final Presence Function(String pin, String? text, Presence sender) deliver;
  final _challenges = LocalChallenges();
  String challenge(String host) => _challenges.challenge(host);
  void reset() => _challenges.reset();

  Presence? receive(String host, Map<String, dynamic> envelope) {
    final body = envelope['offer'];
    if (body is! Map<String, dynamic> || body['kind'] != chatKind) return null;
    if (!_challenges.consume(host, body['challenge'])) return null;
    final pin = body['pin'];
    final text = body['text'];
    final away = body['away'];
    final certificate = envelope['certificate'];
    final signature = envelope['signature'];
    if (pin is! String ||
        !isPin(pin) ||
        pin == identity.pin ||
        !allowed(pin) ||
        away is! bool ||
        (text != null && (text is! String || !validChatText(text))) ||
        certificate is! String ||
        signature is! String ||
        !Identity.verify(
          certificate,
          signature,
          identity.pin,
          body,
          from: host,
        )) {
      return null;
    }
    return deliver(
      pin,
      text as String?,
      away ? Presence.away : Presence.online,
    );
  }
}

Map<String, dynamic> readChatEnvelope(List<int> bytes) =>
    jsonDecode(utf8.decode(bytes)) as Map<String, dynamic>;
