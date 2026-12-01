import 'dart:convert';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:vault_ai_frontend/api_client.dart';
import 'package:vault_ai_frontend/services/inheritance_credentials.dart'
    as inheritance;

void main() {
  test('wrong owner PIN never creates a private inheritance package', () async {
    final keyPair = await X25519().newKeyPair();
    final publicKey = await keyPair.extractPublicKey();
    var verified = 0;
    await expectLater(
      inheritance.encryptVerifiedInheritanceCredentials(
        username: 'Synthetic source vault',
        pin: '123456',
        beneficiaryPkVaultPublic: Uint8List.fromList(publicKey.bytes),
        verifyOwnerPin: (pin) async {
          verified++;
          expect(pin, '123456');
          throw StateError('OPAQUE verification failed');
        },
        accessIsCurrent: () => true,
      ),
      throwsStateError,
    );
    expect(verified, 1);
  });

  test('vault switch after OPAQUE verification prevents escrow', () async {
    final keyPair = await X25519().newKeyPair();
    final publicKey = await keyPair.extractPublicKey();
    var current = true;
    await expectLater(
      inheritance.encryptVerifiedInheritanceCredentials(
        username: 'Synthetic source vault',
        pin: '123456',
        beneficiaryPkVaultPublic: Uint8List.fromList(publicKey.bytes),
        verifyOwnerPin: (_) async => current = false,
        accessIsCurrent: () => current,
      ),
      throwsStateError,
    );
  });

  test('owner escrow, release and beneficiary handoff keep PIN off wire',
      () async {
    final seed = Uint8List.fromList(
      List<int>.generate(32, (i) => (i * 11 + 3) & 255),
    );
    final keyPair = await X25519().newKeyPairFromSeed(seed);
    final publicKey = await keyPair.extractPublicKey();
    const sourceName = 'Synthetic source vault';
    const sourcePin = '71825394';
    var current = true;
    var verified = 0;
    final package = await inheritance.encryptVerifiedInheritanceCredentials(
      username: sourceName,
      pin: sourcePin,
      beneficiaryPkVaultPublic: Uint8List.fromList(publicKey.bytes),
      verifyOwnerPin: (candidate) async {
        expect(candidate, sourcePin);
        verified++;
      },
      accessIsCurrent: () => current,
    );
    expect(verified, 1);

    Map<String, dynamic>? stored;
    var requested = false;
    var approved = false;
    final paths = <String>[];
    final client = VaultAIClient(
      baseUrl: 'https://synthetic.example',
      httpClient: MockClient((request) async {
        paths.add(request.url.path);
        expect(request.body, isNot(contains(sourceName)));
        expect(request.body, isNot(contains(sourcePin)));
        final auth = request.headers['authorization'];
        switch (request.url.path) {
          case '/inheritance/credentials/save':
            expect(auth, 'Bearer synthetic-owner-session');
            stored = Map<String, dynamic>.from(jsonDecode(request.body) as Map);
            return http.Response('{"saved":true}', 200);
          case '/inheritance/access/request':
            expect(auth, 'Bearer synthetic-beneficiary-session');
            requested = true;
            return http.Response('{"status":"cooldown_active"}', 200);
          case '/inheritance/access/approve':
            expect(auth, 'Bearer synthetic-owner-session');
            expect(requested, isTrue);
            approved = true;
            return http.Response('{"status":"approved"}', 200);
          case '/inheritance/credentials/retrieve':
            expect(auth, 'Bearer synthetic-beneficiary-session');
            if (!approved || stored == null) {
              return http.Response('{"detail":"not_released"}', 403);
            }
            return http.Response(jsonEncode(stored), 200);
          case '/inheritance/device/authorize':
            expect(auth, 'Bearer synthetic-beneficiary-session');
            return http.Response('{"token":"synthetic-device-grant"}', 200);
          case '/inheritance/device/consume':
            expect(auth, 'Bearer synthetic-inherited-session');
            expect(jsonDecode(request.body)['token'],
                'synthetic-device-grant');
            return http.Response('{"trusted":true}', 200);
          default:
            fail('Unexpected inheritance path: ${request.url.path}');
        }
      }),
    );

    await client.saveInheritanceCredentials(
      body: package.toRequestBody(beneficiaryLinkId: 7),
      authToken: 'synthetic-owner-session',
    );
    await expectLater(
      client.retrieveInheritanceCredentials(
        linkId: 7,
        authToken: 'synthetic-beneficiary-session',
      ),
      throwsException,
    );
    await client.requestInheritanceAccess(
      linkId: 7,
      authToken: 'synthetic-beneficiary-session',
    );
    await client.approveInheritanceAccess(
      linkId: 7,
      authToken: 'synthetic-owner-session',
    );
    final released = await client.retrieveInheritanceCredentials(
      linkId: 7,
      authToken: 'synthetic-beneficiary-session',
    );
    final revealed = await inheritance.revealInheritanceCredentialsStaged(
      beneficiarySkVault: SecretKey(seed),
      rawPackage: released,
    );
    expect(revealed.username, sourceName);
    expect(revealed.pin, sourcePin);
    final device = await client.authorizeInheritanceDevice(
      linkId: 7,
      authToken: 'synthetic-beneficiary-session',
    );
    await client.consumeInheritanceDeviceAuthorization(
      token: device['token'] as String,
      authToken: 'synthetic-inherited-session',
    );
    expect(paths, [
      '/inheritance/credentials/save',
      '/inheritance/credentials/retrieve',
      '/inheritance/access/request',
      '/inheritance/access/approve',
      '/inheritance/credentials/retrieve',
      '/inheritance/device/authorize',
      '/inheritance/device/consume',
    ]);
    current = false;
  });
}
