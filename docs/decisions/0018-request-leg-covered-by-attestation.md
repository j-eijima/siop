# 0018 — The request leg is covered by attesting the app that answered, not by routing

Superseded in part by [0019](0019-attestation-made-per-response.md): the Android binding.

## Context

Core Section 7 sends the request to `openid:`, a custom scheme. Neither iOS nor Android guarantees
which app opens it, so an app other than the user's SIOP app can receive the request. The response
leg is not exposed in the same way: the `redirect_uri` is https, and Universal Links and App Links
deliver it to the app the RP's own domain names ([0016](0016-pure-and-applied-examples.md)).

What an app that seizes `openid:` can do is narrower than it first looks:

- It cannot answer as any identity the user already has: the key is in the genuine app's key store,
  and the subject is its thumbprint ([0011](0011-identities-per-rp.md)).
- It cannot take a genuine response: that travels on the verified https link.
- It can answer with a key of its own. The user then registers with the RP under an identity whose
  key the impostor holds, and the impostor can sign in as that identity later.

So the harm is the RP accepting a response from an app that is not a genuine SIOP app. Routing the
request to the right app is one way to prevent that, not the only one.

Two ways were weighed:

1. **Route the request through the OS.** Make `authorization_endpoint` an https URL claimed by the
   SIOP app through Universal Links and App Links. The OS then opens the right app. But it replaces
   `openid:`, which Section 7 fixes; each SIOP app needs a domain of its own; and the RP has to know
   in advance which app's domain to call. That is the discovery problem SIOPv2 took on.
2. **Attest the app that answered.** The SIOP app adds an App Attest (iOS) or Key Attestation
   (Android) result to the ID Token, and the RP checks it. An impostor can still receive the
   request, but the RP rejects its response.

## Decision

The request leg is covered by attestation (2), as an applied example. The messages stay exactly as
Section 7 defines them: the attestation is one more claim in the ID Token, which Section 7.4
allows, and an RP that does not know the claim treats the token as a pure self-issued ID Token.
`authorization_endpoint` stays `openid:`.

The attestation is bound to the identity and to the response, so it cannot be lifted from a genuine
response and attached to another. It is signed inside the ID Token, not added after. The platforms
bind it differently:

- **Android** attests the identity's signing key itself: Key Attestation's certificate chain for the
  key in `sub_jwk` names the package and signing certificate that made it. That binds the attestation
  to `sub`, and the ID Token's own signature covers `nonce`. The chain is made once, when the
  identity is created.
- **iOS** cannot attest a Secure Enclave key it signs with; App Attest uses a key of its own. So each
  response carries an App Attest result whose client data covers at least `nonce` and `sub`.

## Consequences

An RP that relies on attestation keeps a list of the SIOP apps it accepts, by App ID or by signing
certificate. The trust roots are Apple's and Google's attestation roots and that list. No operator
takes part in an authentication, and the SIOP app needs no domain.

Being shown an impostor's consent screen is not prevented. That is the general problem of a
malicious app on the device, not one particular to SIOP.

App Attest needs the RP to have seen an attestation for a key before it can check that key's
assertions, so the first answer to an RP carries an attestation and later ones an assertion.

On Android the RP also checks what Key Attestation reports about the device: a verified boot state
and a TEE or StrongBox security level, without which the package name it names could be forged; and
that no certificate in the chain is on Google's attestation revocation list.
