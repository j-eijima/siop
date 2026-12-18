# 0017 — ES256 when the RP registers it; RS256 otherwise; each identity keeps one

## Context

Every implementation signs and verifies RS256 only. Core Section 7.5 says the `alg` value SHOULD be
the default of RS256 and MAY also be ES256. ES256 is what hardware key stores hold: the iOS Secure
Enclave makes only P-256 keys, and Android StrongBox makes P-256 keys on every device that has it,
RSA on few. The applied examples ([0016](0016-pure-and-applied-examples.md)) want a key that cannot
leave the device, so the pure example has to be able to sign ES256.

ES256 cannot simply become the default. An RP that follows Section 7.5 to the letter may accept
RS256 alone, and a token it cannot verify is a failed login. The RP has a standard way to ask:
Section 7.2.1 lets it send Dynamic Client Registration metadata in the `registration` request
parameter, and that metadata includes `id_token_signed_response_alg`, which defaults to RS256.

The subject is the thumbprint of the key ([0011](0011-identities-per-rp.md)), and an RSA key cannot
sign ES256. An identity's algorithm is therefore part of what it is.

## Decision

1. **The RP chooses, through `registration`.** A request whose `registration` carries
   `id_token_signed_response_alg: "ES256"` is answered with ES256. Without it, or with `"RS256"`,
   it is answered with RS256. A `registration` that is not a JSON object, or that names any other
   algorithm, makes the request invalid (`invalid_request`).
2. **Each identity has one algorithm, fixed when its key is made.** An ES256 identity holds a P-256
   key, in the Secure Enclave or StrongBox when the device has one and in the ordinary key store
   otherwise. An RS256 identity holds an RSA-2048 key, as before. A record written before this
   change has no algorithm and is RS256; so is every key taken over from the key-per-RP version.
3. **Only an identity whose algorithm matches the request answers it.** The RP's other identities
   are shown but cannot be chosen for that request. If none matches, the request is treated as one
   from an RP not answered before: responding creates a new identity, with the requested
   algorithm.
4. **The metadata says both:** `id_token_signing_alg_values_supported: ["RS256", "ES256"]`.
5. **Verifiers check the algorithm the request registered**, RS256 when it registered none, and
   accept `sub_jwk` only of the matching key type: RSA for RS256, EC P-256 for ES256. The thumbprint
   follows RFC 7638 for each (`e`, `kty`, `n` and `crv`, `kty`, `x`, `y`). An ES256 signature is the
   64-byte `r ‖ s` of RFC 7518 Section 3.4, not DER.

## Consequences

An RP that switches to ES256 sees a new subject for every user, since each answers it with a new
key. That is the RP's choice to make, and the request page of the test RP shows it.

A Secure Enclave or StrongBox key cannot be exported or restored from a backup. Losing the device
loses the identity, which is what the hardware is for.

Unit tests run where there is no Secure Enclave (macOS `swift test`, the iOS simulator, the JVM), so
they exercise the software P-256 path; the hardware path is reached only on a real device.
