import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:vault_ai_frontend/api_client.dart';
import 'package:vault_ai_frontend/services/session_termination.dart' as st;

void main() {
  test('vault metadata uses session only, with no vault name query key',
      () async {
    const token = 'synthetic-private-session';
    st.SessionTermination.instance.bindSession(token);
    final requests = <http.Request>[];
    final client = VaultAIClient(
      baseUrl: 'https://synthetic.invalid',
      httpClient: MockClient((request) async {
        requests.add(request);
        return http.Response(jsonEncode(<String, dynamic>{
          'vault_id': 'synthetic-vault-id',
          'pin_salt': 'synthetic-salt',
          'kdf_iterations': 600000,
        }), 200);
      }),
    );
    final result = await client.getVaultMeta(
      vaultName: 'Private user-entered vault name', authToken: token,
    );
    expect(result['vault_id'], 'synthetic-vault-id');
    expect(requests, hasLength(1));
    expect(requests.single.url.path, '/vault-meta');
    expect(requests.single.url.hasQuery, false);
    expect(requests.single.headers['Authorization'], 'Bearer $token');
    expect(requests.single.headers['Cache-Control'], contains('no-store'));
  });
}
