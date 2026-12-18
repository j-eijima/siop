# 0016 — The pure example stays inside the protocol; App Clip and attestation are applied examples

## Context

Preventing accidental double registration needs more than a matching `sub`: the same person may
arrive with a different key. The signals that help come in two kinds, and OpenID Connect Core 1.0
can carry both in one ID Token. A value the Self-Issued OP asserts about itself is an ordinary
claim. A value a third party signed, such as Apple's AppTransaction JWS, can travel as an
Aggregated Claim (Section 5.6.2), which the RP validates against that third party's signature, not
the SIOP's. Neither needs anything beyond Core.

The weak point of Section 7 is the request leg. The RP sends the request to `openid:`, a custom
scheme, and neither iOS nor Android guarantees which app opens it. The response leg does not have
this problem: the `redirect_uri` is https, so Universal Links and App Links route it to the app
the RP's own domain names. Making the request leg equally safe through the OS would need an https
`authorization_endpoint` and a domain for the SIOP app, which leaves Section 7 and brings in an
operator.

What the platforms do offer without a domain is attestation. App Attest on iOS and Key Attestation
on Android let the RP check which app produced a response, so a response from an app that seized
`openid:` can be rejected even though the app could not be kept from opening. An App Clip gives the
RP an entry that needs no install. All of these depend on Apple's or Google's services and are not
part of any OpenID specification.

## Decision

The project holds two kinds of example, named as a pair:

- **Pure example implementation** — Core Section 7 only, with claims and Aggregated Claims as Core
  defines them. SIOPKit, siopkit and the test RP's conformance path are this, and conformance never
  requires an App Clip, App Attest or Key Attestation.
- **Applied examples** — built on the pure one, adding a platform's own guarantees to solve a
  concrete problem, such as covering the request leg's weakness or avoiding double registration.
  App Clip, App Attest and Key Attestation belong here. They live under `applied/`.

"Pure" and "applied" are chosen as a pair, as in mathematics, so that neither reads as lesser:
"advanced" would make the pure example sound introductory, and "practical" would make it sound
unusable. This replaces the earlier stance of leaving attestation aside as an experimental idea.

## Consequences

The README introduces both terms, since the project as a whole is still called an example
implementation.

An RP that relies on attestation keeps a list of the SIOP apps it accepts. That is a trust decision
about app vendors, made once by the RP; no operator takes part in each authentication.
