import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:vault_ai_frontend/api_client.dart';
import 'package:vault_ai_frontend/main.dart' show vlog;
import 'package:vault_ai_frontend/services/auth_retry.dart';

void main() {
  test('debug login events redact credential metadata', () {
    final lines = <String>[];
    runZoned(
      () => vlog('login.test', {
        'entry_type': 'username',
        'pin_len': 6,
        'identifier_len': 19,
      }),
      zoneSpecification: ZoneSpecification(
        print: (_, __, ___, line) => lines.add(line),
      ),
    );
    expect(lines, hasLength(1));
    expect(lines.single, contains('entry_type=username'));
    expect(lines.single, contains('pin_len=<redacted>'));
    expect(lines.single, contains('identifier_len=<redacted>'));
  });

  test(
    'legacy auth request remains functional without length diagnostics',
    () async {
      final lines = <String>[];
      http.Request? sent;
      await runZoned(
        () async {
          final client = VaultAIClient(
            baseUrl: 'https://example.invalid',
            httpClient: MockClient((request) async {
              sent = request;
              return http.Response(
                '{"detail":{"code":"auth_temporarily_unavailable"}}',
                503,
              );
            }),
          );
          await expectLater(
            client.authLogin(vaultName: 'synthetic-vault', pin: '654321'),
            kPrivateOnlyTransportRejectPin ? throwsStateError : throwsA(isA<AuthServiceUnavailableException>()),
          );
        },
        zoneSpecification: ZoneSpecification(
          print: (_, __, ___, line) => lines.add(line),
        ),
      );
      if (kPrivateOnlyTransportRejectPin) {
        expect(sent, isNull);
        expect(lines.join(), isNot(contains('654321')));
        return;
      }
      expect(sent, isNotNull);
      expect(sent!.url.path, '/auth/login');
      final body = jsonDecode(sent!.body) as Map<String, dynamic>;
      expect(body['pin'], '654321');
      expect(body['username_lookup'], isA<String>());
      expect(body, isNot(contains('vault_name')));

      final preflight = lines
          .where((line) => line.contains('auth.login.preflight'))
          .join('\n');
      expect(preflight, isNotEmpty);
      expect(preflight, contains('x_device_id_present='));
      expect(preflight, isNot(contains('body_len')));
      expect(preflight, isNot(contains('vault_name_len')));
      expect(preflight, isNot(contains('pin_len')));
      expect(preflight, isNot(contains('654321')));
      expect(preflight, isNot(contains('synthetic-vault')));
    },
  );

  test(
    'web sign-in preflight emits event types without input characteristics',
    () {
      final source = File('lib/main.dart').readAsStringSync();
      final start = source.indexOf(
        '// Preflight: verify the entered identifier',
      );
      final end = source.indexOf(
        'final loginResult = await zk.loginVault(',
        start,
      );
      expect(start, greaterThanOrEqualTo(0));
      expect(end, greaterThan(start));
      final preflight = source.substring(start, end);
      expect(preflight, contains('last_step=preflight type=InvalidUsername'));
      expect(
        preflight,
        contains('last_step=preflight type=InvalidVaultHandle'),
      );
      expect(preflight, contains('page/submit_entry'));
      expect(preflight, isNot(contains('vaultName.length')));
      expect(preflight, isNot(contains('pin.length')));
      expect(preflight, isNot(contains('e.message')));
    },
  );
}
