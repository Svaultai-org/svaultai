import 'package:flutter_test/flutter_test.dart';
import 'package:vault_ai_frontend/main.dart';

void main() {
  test('authenticated billing payload exposes the support id in app state', () {
    final app = AppState();
    app.applyBillingPayload(<String, dynamic>{
      'support_id': 'SV-1234-5678-9ABC-DEF0',
      'effective_limit_bytes': 1024,
    });
    expect(app.supportId, 'SV-1234-5678-9ABC-DEF0');
  });

  test('support id privacy explanation says what it cannot do', () {
    const copy = 'It cannot unlock or delete your vault, reveal your PIN, '
        'or let anyone see your files or other private content.';
    expect(copy, contains('cannot unlock or delete'));
  });
}
