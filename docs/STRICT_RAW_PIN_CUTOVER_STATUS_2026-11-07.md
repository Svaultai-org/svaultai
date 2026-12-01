# Strict raw-PIN cutover status

The server fence is **default-off**; verify its live setting before claiming a
strict cutover. `VAULTAI_STRICT_RAW_PIN_INGRESS_ENABLED=true` rejects all
64 registered legacy PIN-capable method/path pairs, plus retired
`POST /auth/signup`, before the Python application
reads their body, including `/auth/login`, multipart forms, and the three
conditional chunked-upload paths. Rejection is global: there is no legacy-only
account exemption. The registered-route/body-model test must be updated if a
new authentication PIN field is added; it fails when that field is missing
from the explicit manifest.
The exact 64 method/path pairs are listed in
`docs/STRICT_RAW_PIN_INGRESS_AUDIT_2026-11-07.md` and executable in
`vault_ai_backend/strict_raw_pin_ingress_gate.py`.

The same flag rejects an older `POST /auth/zk-login-finalize` before reading its
body or consuming its OPAQUE login slot. A current client must send exactly one
`X-SVaultAI-Strict-Pin-Free-Client: v1` header. This is a **compatibility
signal, not cryptographic client attestation**. It cannot authorize content
access or bypass the old-route fence. The endpoint still runs OPAQUE and the
existing server-side offer/permission checks before issuing a session. An
unmodified older client cannot supersede an active session when the strict
flag is on. A modified client could assert the header, so this is not a proof
that its code has private-feature parity.

## Product parity and remaining cutover work

| Old path group | Existing private path or behavior | Cutover gap |
| --- | --- | --- |
| `/auth/login` | OPAQUE `/auth/zk-login-init` and `/auth/zk-login-finalize` | Legacy-only vaults cannot sign in once global strict mode is on. They need an owner-safe adoption/recovery path and device releases. |
| Saved items, logins, Memory | Ciphertext-first `/vault/ciphertext/vault-items`, `/vault/ciphertext/vault-ai-memory`, credential V2, and owner-only migration/export routes exist | Existing PIN-encrypted records need a complete owner-side migration and exact content verification. Old read/write aliases are unavailable in strict mode. |
| Files, uploads, rename/delete | `/vault/file-v2/*`, signed V2 create/mutation offers, metadata inventory and migration routes exist | Existing file content/metadata and pending legacy chunked uploads need verified migration. `/name-file`, related-file lookup, text extraction, and old aliases are unavailable in strict mode. |
| Chat and analysis | `/chat/zk/general` handles general questions; private vault lookup is client-local; signed private chat is staged | The old `/chat` and deep-answer paths are blocked. Full private text, photo, audio, video, and follow-up parity needs client and data readiness; the server must never receive decrypted private content merely to restore AI answers. |
| Beneficiary/inheritance | `/beneficiary/zk-create`, `/beneficiary/zk-link`, and V2 inheritance routes exist | Old mixed PIN/proof list, transfer, cancel, claim, and delete routes are blocked. A complete proof-only successor and owner-side package migration are required for older links/content. |
| Wallet/crypto | `/vault/wallet-v2` and `/vault/wallet-backup-v2` ciphertext paths exist | Old crypto-record actions are blocked; legacy records need migration. Wallet transaction behavior must not silently fall back to server-side key access. |
| Device self-approval, imports, deletion, Security Center | Separate `/devices/request-self-approval-proof` and `/devices/finalize-self-approval-proof` routes consume pending-device OPAQUE proof; `/imports/session/*` uses a trusted PIN-free session; `/vault/delete/confirm-proof` uses a one-use OPAQUE proof. The OPAQUE Security Center analyzes passwords on the device and the client refuses the old server analyzer. | Verify the corresponding backend gates and signed offers, then test those client paths on web, iOS, and Android. Legacy-only vaults still need an owner-safe upgrade or recovery path. |

Strict mode still blocks the old PIN-capable URLs:
`/devices/request-self-approval`, `/devices/finalize-self-approval`,
`/imports/start`, `/imports/{import_id}/cancel`,
`/imports/{import_id}/complete`, `/vault/delete/confirm`,
`/security-center/analyze-passwords`, and the old `/delete-file` and
`/manage/file` aliases. The separate device, import, delete, and local
Security Center paths above preserve those actions for eligible OPAQUE
sessions; they do not make the old URLs safe to exempt from the fence.
Beneficiary list, transfer, cancel, claim, and delete must likewise use their
separate proof-only clients and routes, not the old mixed PIN/proof URLs.

Source and focused-test pointers for this correction:
`vault_ai_backend/routes/device_routes.py` with
`test_zk_pending_device_proof_2026_11_04.py`;
`vault_ai_backend/routes/import_batch_routes.py` with
`test_zk_import_batch_session_actions_2026_11_04.py`;
`vault_ai_backend/routes/vault_delete_routes.py` with
`test_zk_delete_proof_contract_2026_11_04.py`;
`vault_ai_frontend/lib/security_center_page.dart` and
`vault_ai_frontend/lib/api_client.dart` with
`test/security_center_opaque_routing_test.dart`,
`test/zk_local_password_analysis_test.dart`,
`test/zk_pending_device_proof_client_test.dart`, and
`test/zk_safe_action_request_shape_test.dart`.

The strict fence makes the server decline these old contracts; it does not
prove that every released client avoids sending a PIN. Complete web/iOS/Android
transport tests, owner-side migration, feature parity, and release checks are
required before the flag can be turned on without broad loss of access.
The reverse proxy can receive request bytes before ASGI rejects them. The
synthetic tests prove zero application body reads, not zero network transfer.
