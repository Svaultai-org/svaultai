import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  test(
    'web OPAQUE loader retries transient module initialization failures',
    () {
      final source = File(
        'web/assets/opaque/vaultai-opaque-init.js',
      ).readAsStringSync();

      expect(
        source,
        contains('for (let attempt = 0; attempt < 3; attempt += 1)'),
      );
      expect(source, contains('await import('));
      expect(source, contains('opaque_retry='));
      expect(
        source,
        contains('globalThis.vaultaiOpaqueClient = opaque.client'),
      );
      expect(source, contains('throw lastError'));
    },
  );
}
