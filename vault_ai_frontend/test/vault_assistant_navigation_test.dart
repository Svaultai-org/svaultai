import 'package:flutter_test/flutter_test.dart';
import 'package:vault_ai_frontend/services/vault_assistant_navigation.dart';

void main() {
  test('opens every supported vault destination', () {
    const cases = <String, VaultAssistantDestination>{
      'Take me to my files': VaultAssistantDestination.files,
      'Open Logins': VaultAssistantDestination.logins,
      'show me the Assets section': VaultAssistantDestination.assets,
      'Go to concierge': VaultAssistantDestination.concierge,
      'Open expiring items': VaultAssistantDestination.expiry,
      'Navigate to memories': VaultAssistantDestination.memory,
      'Bring me to inheritance': VaultAssistantDestination.inheritance,
      'Switch to settings': VaultAssistantDestination.settings,
      'Show me storage & pricing': VaultAssistantDestination.storage,
      'Where is my dashboard?': VaultAssistantDestination.dashboard,
      'View chat': VaultAssistantDestination.chat,
    };
    for (final entry in cases.entries) {
      expect(
        parseVaultAssistantNavigation(entry.key)?.destination,
        entry.value,
        reason: entry.key,
      );
    }
  });

  test('does not steal record lookup or mutation prompts', () {
    const prompts = <String>[
      'Open my passport file',
      'Show me my GitHub login',
      'Find the photo of me at the beach',
      'Delete my blue folder',
      'What is my favorite color?',
      'Tell me about crypto',
    ];
    for (final prompt in prompts) {
      expect(parseVaultAssistantNavigation(prompt), isNull, reason: prompt);
    }
  });
}
