import 'package:vault_ai_frontend/services/zk_auth_service.dart'
    show kSignedBeneficiaryClientEnabled;
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:vault_ai_frontend/api_client.dart';

void main() {
  test('supported beneficiary calls send only an OPAQUE proof', () async {
    final sent = <http.Request>[];
    final client = VaultAIClient(
      baseUrl: 'https://example.invalid',
      httpClient: MockClient((request) async {
        sent.add(request);
        return http.Response('{}', 200);
      }),
    );
    await client.listBeneficiaries(
      vaultName: 'synthetic-vault',
      authToken: 'synthetic-bearer',
      zkProofToken: 'proof-one',
    );
    await client.listInheritances(
      vaultName: 'synthetic-vault',
      authToken: 'synthetic-bearer',
      zkProofToken: 'proof-two',
    );
    final private =
        kEnableZkPrivateOnlyUnlock || kSignedBeneficiaryClientEnabled;
    final request = client.requestTransfer(
      linkId: 7,
      vaultName: 'synthetic-vault',
      authToken: 'synthetic-bearer',
      zkProofToken: 'proof-three',
    );
    if (private) {
      await expectLater(request, throwsStateError);
    } else {
      await request;
    }
    await client.cancelTransfer(
      linkId: 7,
      vaultName: 'synthetic-vault',
      authToken: 'synthetic-bearer',
      zkProofToken: 'proof-four',
    );
    expect(sent.map((request) => request.url.path).toList(), [
      private ? '/beneficiary/proof/list-mine' : '/beneficiary/list-mine',
      private
          ? '/beneficiary/proof/list-inheritances'
          : '/beneficiary/list-inheritances',
      if (!private) '/beneficiary/request-transfer',
      private
          ? '/beneficiary/proof/cancel-transfer'
          : '/beneficiary/cancel-transfer',
    ]);
    final proofs = [
      'proof-one',
      'proof-two',
      if (!private) 'proof-three',
      'proof-four'
    ];
    for (var index = 0; index < sent.length; index++) {
      final body = jsonDecode(sent[index].body) as Map<String, dynamic>;
      expect(body.containsKey('pin'), isFalse);
      expect(body.containsKey('vault_name'), isFalse);
      expect(body['zk_proof_token'], proofs[index]);
      if (index >= 2) expect(body['link_id'], 7);
    }
  });

  test('signed beneficiary rejects PIN while legacy retains its contract',
      () async {
    http.Request? sent;
    final client = VaultAIClient(
      baseUrl: 'https://example.invalid',
      httpClient: MockClient((request) async {
        sent = request;
        return http.Response('{}', 200);
      }),
    );
    final call = client.listBeneficiaries(
      vaultName: 'synthetic-vault',
      authToken: 'synthetic-bearer',
      pin: 'synthetic-legacy-pin',
    );
    if (kSignedBeneficiaryClientEnabled || kEnableZkPrivateOnlyUnlock) {
      await expectLater(call, throwsStateError);
      expect(sent, isNull);
      return;
    }
    await call;
    expect(jsonDecode(sent!.body), {'pin': 'synthetic-legacy-pin'});
  });
}
