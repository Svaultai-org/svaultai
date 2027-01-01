import 'dart:convert';

Map<String, dynamic> syntheticReleaseOffer(String legacyToken) {
  if (!const bool.fromEnvironment('VAULTAI_ENABLE_SIGNED_READ_OFFERS')) {
    return {'session_token': legacyToken};
  }
  return {
    'session_token': base64UrlEncode([4, 7, 255, ...List.filled(48, 7)]),
    'pin_free_read_offers_signed': true,
    'pin_free_memory_signed': true,
    'pin_free_memory_v2': true,
      'pin_free_legacy_item_read': true,
      'pin_free_legacy_file_list': true,
      'pin_free_legacy_file_download': true,
      'pin_free_v2_file_upload': true,
      'pin_free_file_create_signed': true,
      'pin_free_file_mutation_signed': true,
      'pin_free_password_analysis_signed': true,
      'pin_free_beneficiary_signed': true,
      'pin_free_beneficiary_v2': true,
      'pin_free_auth_device_signed': true,
      'pin_free_import_signed': true,
      'pin_free_private_chat_signed': true,
  };
}
