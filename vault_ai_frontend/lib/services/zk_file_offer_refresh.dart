import 'dart:convert';

/// Client-side shape check for a server-signed offer upgrade. The server MAC
/// is checked again on the next request; this verifies that the response did
/// not change session identity or unexpectedly grant unrelated capabilities.
bool validFileOfferRefresh({
  required String currentToken,
  required Map<String, dynamic> response,
  required bool requestPrivateChat,
}) {
  if (response['pin_free_read_offers_signed'] != true ||
      response['pin_free_legacy_item_read'] != true ||
      response['pin_free_legacy_file_list'] != true ||
      response['pin_free_legacy_file_download'] != true ||
      response['pin_free_private_chat_signed'] != requestPrivateChat) {
    return false;
  }
  final renewedToken = response['session_token'];
  if (renewedToken is! String || renewedToken.isEmpty) return false;
  try {
    final old = _signedClaims(currentToken);
    final renewed = _signedClaims(renewedToken);
    if (old == null || renewed == null || (old.bits & 1) == 0 ||
        !_sameBytes(old.id, renewed.id)) {
      return false;
    }
    final expected = old.bits | 2 | 4 | (requestPrivateChat ? 512 : 0);
    return renewed.bits == expected;
  } on FormatException {
    return false;
  }
}

({List<int> id, int bits})? _signedClaims(String token) {
  final wire = base64Url.decode(base64Url.normalize(token));
  if (wire.length == 50 && wire[0] == 3) {
    return (id: wire.sublist(2, 18), bits: wire[1]);
  }
  if (wire.length == 51 && wire[0] == 4) {
    final bits = (wire[1] << 8) | wire[2];
    if (bits <= 255 || (bits & ~2047) != 0 ||
        ((bits & 512) != 0 && (bits & 7) != 7)) {
      return null;
    }
    return (id: wire.sublist(3, 19), bits: bits);
  }
  return null;
}

bool _sameBytes(List<int> left, List<int> right) {
  if (left.length != right.length) return false;
  for (var i = 0; i < left.length; i++) {
    if (left[i] != right[i]) return false;
  }
  return true;
}
