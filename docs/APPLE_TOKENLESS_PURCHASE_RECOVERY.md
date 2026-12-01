# Older Apple purchases without an account token

## Why automatic first binding is blocked

Apple's `appAccountToken` is a UUID supplied by SVaultAI when a purchase is
made. Apple omits it from the signed transaction if it was not supplied. The
`originalTransactionId` and `appTransactionId` identify the Apple purchase
chain and app download, but neither identifies an SVaultAI vault. StoreKit's
`Transaction.jwsRepresentation` is the same JWS the server can obtain through
the App Store Server API or notifications. Sending that JWS after a device
restore therefore gives the server no proof that the bearer session belongs to
the buyer. `AppStore.sync()` may prompt for the App Store account on the device,
but does not bind a fresh server challenge or SVaultAI account to the signed
transaction.

`Set App Account Token` updates the token of an existing transaction. It is an
operator decision, not an Apple ownership check: choosing a vault's token
without independently checking the claimant would cause Apple to sign the
incorrect association.

The API returns the same HTTP 409 code for unbound tokenless and already-bound
purchases. Neither response grants entitlement or reveals which state applies.
The iOS UI directs the customer to purchase support instead of asking them to
repeat Restore Purchases indefinitely.

## Support recovery procedure

1. Ask the customer, while signed in to the intended vault, to contact
   `vaultai@svaultai.com` with the **Apple order ID** shown in their App Store
   purchase history. Do not ask for a vault name, PIN, raw JWS, Apple password,
   or verification code. Apple documents the order ID specifically for support
   lookup.
2. An authorized operator uses Apple's **Look Up Order ID** API to verify the
   order is for this app and product, then verifies the signed transaction and
   its current subscription status. Check the immutable purchase and original
   transaction ownership rows before any change. If either is already bound to
   another vault, stop; never silently transfer it.
3. The order ID is evidence for review, **not sufficient on its own to make an
   automatic entitlement claim**. Confirm the claimant controls the Apple
   purchase history in an Apple-hosted, interactive support session and the
   target vault through a fresh authenticated support request. If that cannot
   be established, keep the purchase unbound and handle the billing dispute
   with Apple rather than assigning it to a vault by guesswork.
4. Only after documented review, an authorized operator may use Apple's
   **Set App Account Token** API with the intended vault's opaque billing UUID.
   Fetch and verify fresh Apple-signed transaction data containing that token,
   then let the normal immutable entitlement path apply it. Keep an audit record
   of the order ID, transaction IDs, reviewer, decision, and result without
   storing the PIN or receipt JWS in support notes.

No automatic recovery endpoint or operator binding tool is implemented by this
change. The manual step is deliberate because Apple's available signed fields
cannot establish an older purchase's original SVaultAI vault owner.

## Apple sources

- [Signed transaction fields](https://developer.apple.com/documentation/appstoreserverapi/jwstransactiondecodedpayload)
- [StoreKit transaction and JWS equivalence](https://developer.apple.com/documentation/storekit/transaction)
- [Restore and AppStore.sync](https://developer.apple.com/documentation/storekit/appstore/sync%28%29)
- [Look Up Order ID](https://developer.apple.com/documentation/appstoreserverapi/look-up-order-id)
- [Set App Account Token](https://developer.apple.com/documentation/appstoreserverapi/set-app-account-token)
