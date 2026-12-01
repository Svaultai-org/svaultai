# SVaultAI Daybreak security release checkpoint — 1 December 2026

This is a work checkpoint, not a declaration that all 28 findings are fixed or that a new client release is live.

## Live

- Production database is at migration 0085. The pre-stage backup and compatible rollback image remain on the VPS.
- The staged backend image `vaultai-backend:daybreak-stage-613bc6ce` is live with legacy PIN routes still available. Its strict raw-PIN ingress flag is **off** to preserve existing vault features.
- The public `/health` and `/release.json` 30-request checks passed after the backend stage. The web release remains `a4aa6538e95892e0f712b82a24b6b5833ede8611`.
- Effective chat and intent models are `gpt-5.4-mini` and `gpt-6-luna`; approved vision remains `gpt-4o-mini`.
- Google Play billing bridge revision `svaultai-google-play-billing-00007-nof` now serves 100% of bridge traffic. The first canary failed because Google Play's real catalog response exceeded the new 65,536-byte stream cap; its fixed diagnostic log reported `publisher_response_too_large`. The correction keeps subscription responses capped at 65,536 bytes and bounds catalog responses at 1 MiB. A signed, read-only catalog probe from the production backend passed all eight products against the zero-traffic canary and again through the normal live bridge URL after the traffic switch. The old `closed8-1ff1e233` revision remains available for rollback. Revision environment fingerprints matched before the switch (`80546ce8bc2366aa4b3f01aed1bec146dfa70cc8e0e290fde3989d073b4b3ae9`). No purchase or entitlement was changed by these checks.

## Local branch

- Branch `fix/daybreak-20261201` has default-off private media approval, one-use OPAQUE proof, a Redis-backed per-vault provider budget, native PDF preview from in-memory bytes, fresh-index private chat follow-ups, and bounded local JPEG/PNG color lookup. The image decode runs off the mobile UI thread. Private V2 file metadata can now page beyond the first 100 files; client content reading remains bounded and marks skipped content incomplete. A selected verified V2 text file can show a short local excerpt without a provider packet, and a single newly uploaded V2 file can seed an immediate, session-bound local follow-up. Verifier retirement requires a signed Memory access offer; owner migration can continue past an unreadable old saved item while preserving it and withholding retirement.
- The private image lookup recognizes broad colors only. It does not identify people, clothing, objects, scenes, video frames, or spoken content. Unsupported and skipped photos mark search incomplete.
- The integrated branch passed 77 focused Flutter tests, plus 43 with private chat enabled. Four focused backend pagination tests passed in the isolated agent branch, including disposable PostgreSQL checks for tied timestamps and vault isolation. The current integrated iOS Simulator build completed successfully on 1 December. An Android x64 debug APK also built earlier with a temporary, uncommitted test-dependency pin; SHA-256 `c16dd063826d80a0e36011bdc3f464b46992fcd6260bcc647eefd6edf285ef0b`. These are compile and synthetic checks, not signed store bundles or device validation. The arm64 debug artifact and release-signing file are absent from this worktree. A prior Play upload keystore and owner-only signing config were located elsewhere; the keystore's local permissions were tightened from 644 to 600 without opening its contents.
- The strict production profile still fails closed because `kSignedPrivateChatLocalReadersReady` is false. Backend migrations 0086/0087 and the related client flags are not live.

## Release blockers

1. The live legacy `/chat` still sends decrypted, regex-redacted user text to OpenAI. A synthetic unlabeled recovery phrase and address passed through the redactor unchanged. The local client branch blocks legacy chat PIN serialization before network, but its private chat replacement is incomplete; publishing that client now would interrupt private and attachment chat. Closing this safely requires private chat parity and retiring the old route; a server-only regex patch would not prove privacy.
2. Existing OPAQUE vaults retain legacy PIN verifiers and older ciphertext. Owner-side exact readback and migration must complete before irreversible verifier retirement. Turning on the 64-route ingress fence now would interrupt customer features.
3. Web, iOS, and Android have not been built, installed, and exercised from one final strict source commit. The existing 28 Daybreak cards refer to an older scanned revision and still need current-release verification.
4. Incremental Codex Security diff scan `9f2ecac2-6f86-49c1-a70e-66f86e6c72b3` has a saved threat-model draft, but its required changed-file inventory failed because the bundled macOS native module has a code-signature Team ID mismatch. No discovery or no-findings result exists. Automatic approval review rejected permanently failing the scan because the state may be recoverable; leave it intact for plugin repair/resume.

Do not enable strict raw-PIN ingress, clear legacy verifiers, apply backend migrations 0086/0087, publish mobile builds, or mark the 28 findings resolved solely from this checkpoint. Preserve the live backend's compatible rollback path.
