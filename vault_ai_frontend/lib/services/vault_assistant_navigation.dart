enum VaultAssistantDestination {
  dashboard,
  chat,
  files,
  logins,
  assets,
  concierge,
  expiry,
  memory,
  inheritance,
  settings,
  storage,
}

class VaultAssistantNavigationCommand {
  final VaultAssistantDestination destination;
  final String label;

  const VaultAssistantNavigationCommand(this.destination, this.label);
}

final RegExp _navigationOpening = RegExp(
  r'^\s*(?:please\s+)?(?:go|navigate|take\s+me|bring\s+me|open|show\s+me|'
  r'view|switch|where\s+(?:is|are))\s+(?:to\s+)?',
  caseSensitive: false,
);

String _normalizeNavigationTarget(String value) => value
    .toLowerCase()
    .replaceAll('&', ' and ')
    .replaceAll(RegExp(r'''["'`]+'''), ' ')
    .replaceAll(RegExp(r'[^a-z0-9]+'), ' ')
    .replaceAll(RegExp(r'\s+'), ' ')
    .trim();

VaultAssistantNavigationCommand? parseVaultAssistantNavigation(
  String prompt,
) {
  if (!_navigationOpening.hasMatch(prompt)) return null;
  var target = prompt.replaceFirst(_navigationOpening, '');
  target = target.replaceFirst(
    RegExp(r'^\s*(?:the\s+)?(?:my\s+)?(?:vault\s+)?', caseSensitive: false),
    '',
  );
  target = target.replaceFirst(
    RegExp(
      r'\s+(?:page|screen|section|area|tab)(?:\s+please)?[.!?]*\s*$',
      caseSensitive: false,
    ),
    '',
  );
  target = target.replaceFirst(
    RegExp(r'\s+please[.!?]*\s*$', caseSensitive: false),
    '',
  );
  final normalized = _normalizeNavigationTarget(target);
  const destinations = <String, VaultAssistantNavigationCommand>{
    'dashboard': VaultAssistantNavigationCommand(
      VaultAssistantDestination.dashboard,
      'Dashboard',
    ),
    'home': VaultAssistantNavigationCommand(
      VaultAssistantDestination.dashboard,
      'Dashboard',
    ),
    'chat': VaultAssistantNavigationCommand(
      VaultAssistantDestination.chat,
      'Chat',
    ),
    'assistant': VaultAssistantNavigationCommand(
      VaultAssistantDestination.chat,
      'Chat',
    ),
    'files': VaultAssistantNavigationCommand(
      VaultAssistantDestination.files,
      'Files',
    ),
    'documents': VaultAssistantNavigationCommand(
      VaultAssistantDestination.files,
      'Files',
    ),
    'folders': VaultAssistantNavigationCommand(
      VaultAssistantDestination.files,
      'Files',
    ),
    'logins': VaultAssistantNavigationCommand(
      VaultAssistantDestination.logins,
      'Logins & Secure Items',
    ),
    'secure items': VaultAssistantNavigationCommand(
      VaultAssistantDestination.logins,
      'Logins & Secure Items',
    ),
    'passwords': VaultAssistantNavigationCommand(
      VaultAssistantDestination.logins,
      'Logins & Secure Items',
    ),
    'assets': VaultAssistantNavigationCommand(
      VaultAssistantDestination.assets,
      'Assets',
    ),
    'crypto': VaultAssistantNavigationCommand(
      VaultAssistantDestination.assets,
      'Assets',
    ),
    'crypto vault': VaultAssistantNavigationCommand(
      VaultAssistantDestination.assets,
      'Assets',
    ),
    'wallet': VaultAssistantNavigationCommand(
      VaultAssistantDestination.assets,
      'Assets',
    ),
    'concierge': VaultAssistantNavigationCommand(
      VaultAssistantDestination.concierge,
      'Concierge',
    ),
    'expiry': VaultAssistantNavigationCommand(
      VaultAssistantDestination.expiry,
      'Expiry',
    ),
    'expiring items': VaultAssistantNavigationCommand(
      VaultAssistantDestination.expiry,
      'Expiry',
    ),
    'memory': VaultAssistantNavigationCommand(
      VaultAssistantDestination.memory,
      'Memory',
    ),
    'memories': VaultAssistantNavigationCommand(
      VaultAssistantDestination.memory,
      'Memory',
    ),
    'inheritance': VaultAssistantNavigationCommand(
      VaultAssistantDestination.inheritance,
      'Inheritance',
    ),
    'beneficiaries': VaultAssistantNavigationCommand(
      VaultAssistantDestination.inheritance,
      'Inheritance',
    ),
    'settings': VaultAssistantNavigationCommand(
      VaultAssistantDestination.settings,
      'Settings',
    ),
    'account settings': VaultAssistantNavigationCommand(
      VaultAssistantDestination.settings,
      'Settings',
    ),
    'storage': VaultAssistantNavigationCommand(
      VaultAssistantDestination.storage,
      'Storage & pricing',
    ),
    'storage and pricing': VaultAssistantNavigationCommand(
      VaultAssistantDestination.storage,
      'Storage & pricing',
    ),
    'pricing': VaultAssistantNavigationCommand(
      VaultAssistantDestination.storage,
      'Storage & pricing',
    ),
    'billing': VaultAssistantNavigationCommand(
      VaultAssistantDestination.storage,
      'Storage & pricing',
    ),
  };
  return destinations[normalized];
}
