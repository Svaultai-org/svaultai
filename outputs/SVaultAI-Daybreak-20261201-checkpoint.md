# SVaultAI Daybreak security release checkpoint — 1 December 2026

This is a work checkpoint, not a declaration that all 28 findings are fixed or that a new client release is live.

## Live

- Production database is at migration 0085. The pre-stage backup and compatible rollback image remain on the VPS.
- The staged backend image `vaultai-backend:daybreak-stage-613bc6ce` is live with legacy PIN routes still available. Its strict raw-PIN ingress flag is **off** to preserve existing vault features.
- The public `/health` and `/release.json` 30-request checks passed after the backend stage. The web release remains `a4aa6538e95892e0f712b82a24b6b5833ede8611`.
- Effective chat and intent models are `gpt-5.4-mini` and `gpt-6-luna`; approved vision remains `gpt-4o-mini`.

## Local branch

- Branch `fix/daybreak-20261201` has default-off private media approval, one-use OPAQUE proof, a Redis-backed per-vault provider budget, native PDF preview from in-memory bytes, fresh-index private chat follow-ups, and bounded local JPEG/PNG color lookup. The image decode runs off the mobile UI thread. Verifier retirement now also requires a signed Memory access offer (commit `6d2e219d`), with 27 focused tests passed and 2 isolated-database tests skipped.
- The private image lookup recognizes broad colors only. It does not identify people, clothing, objects, scenes, video frames, or spoken content. Unsupported and skipped photos mark search incomplete.
- Focused combined Flutter tests passed: 24 image/PDF/chat tests on the integrated branch. The iOS Simulator build passed before the local image-color commit. Android build was still pending at this checkpoint.
- The strict production profile still fails closed because `kSignedPrivateChatLocalReadersReady` is false. Backend migrations 0086/0087 and the related client flags are not live.

## Release blockers

1. The live legacy `/chat` still sends decrypted, regex-redacted user text to OpenAI. A synthetic unlabeled recovery phrase and address passed through the redactor unchanged. The local client branch blocks legacy chat PIN serialization before network, but its private chat replacement is incomplete; publishing that client now would interrupt private and attachment chat. Closing this safely requires private chat parity and retiring the old route; a server-only regex patch would not prove privacy.
2. Existing OPAQUE vaults retain legacy PIN verifiers and older ciphertext. Owner-side exact readback and migration must complete before irreversible verifier retirement. Turning on the 64-route ingress fence now would interrupt customer features.
3. The Google Play billing bridge's 8-product and 8 KiB patches are tested in source but not live. The live signed catalog lacks the required `catalog_version`; Cloud Run verification fails. Google Cloud Console is signed in, but Cloud Shell is waiting for its separate Google authorization code before a no-traffic revision can be staged.
4. Web, iOS, and Android have not been built, installed, and exercised from one final strict source commit. The existing 28 Daybreak cards refer to an older scanned revision and still need current-release verification.

Do not enable strict raw-PIN ingress, clear legacy verifiers, apply backend migrations 0086/0087, publish mobile builds, or mark the 28 findings resolved solely from this checkpoint. Preserve the live backend's compatible rollback path.
