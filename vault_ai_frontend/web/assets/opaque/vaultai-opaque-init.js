// vaultai-opaque-init.js — glue between the vendored
// @serenity-kit/opaque ESM bundle and Dart via dart:js_interop.
//
// This file is intentionally tiny. It:
//   1. Imports the ESM module.
//   2. Awaits its `ready` Promise (WASM instantiation).
//   3. Attaches only the CLIENT half to `globalThis` under the
//      Svaultai namespace, so Dart's JS interop can call it.
//   4. Sets `globalThis.vaultaiOpaqueReady` to a Promise that
//      resolves once the WASM is instantiated. Dart awaits this
//      before making any client.* call.
//
// The SERVER half of the bundle is deliberately NOT exposed to
// window. The client-side has no legitimate need to run the server
// role. Attaching only `client` closes off the accidental
// "startServerLogin in the browser" foot-gun.
//
// The bundle contains the audited RFC 9807 opaque-ke Rust core as
// WebAssembly. No custom cryptography lives in this file.

// Marker used by Dart to double-check the vendored bundle version.
// Bump manually when the vendored ESM is refreshed.
globalThis.vaultaiOpaqueVendorVersion = "@serenity-kit/opaque@1.1.0";

globalThis.vaultaiOpaqueReady = (async () => {
  let lastError;
  for (let attempt = 0; attempt < 3; attempt += 1) {
    try {
      // A cache-busting retry is used only after a failed module fetch or
      // instantiation. Normal loads keep the stable URL and browser cache.
      const suffix = attempt === 0
        ? ""
        : `?opaque_retry=${attempt}&v=1.1.0`;
      const opaque = await import(`./serenity-kit-opaque.esm.js${suffix}`);
      await opaque.ready;
      globalThis.vaultaiOpaqueClient = opaque.client;
      return true;
    } catch (error) {
      lastError = error;
      if (attempt < 2) {
        await new Promise((resolve) => setTimeout(resolve, 250 * (attempt + 1)));
      }
    }
  }
  throw lastError || new Error("OPAQUE client initialization failed");
})();

globalThis.vaultaiOpaqueReady.catch((err) => {
  console.error("[vaultai-opaque-init] failed to initialize WASM:", err);
});
