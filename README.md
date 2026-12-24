# SIOP for OpenID Connect Core Section 7

**English** | [日本語](README.ja.md)

An example implementation of
[Section 7, Self-Issued OpenID Provider](https://openid.net/specs/openid-connect-core-1_0.html#SelfIssued)
of OpenID Connect Core 1.0.

A Self-Issued OpenID Provider (SIOP) does away with the authorization server: the end user's own
device acts as the OpenID Provider. It signs an ID Token with a key it holds and carries the
matching public key inside the token as `sub_jwk`. The subject identifier `sub` is the JWK
thumbprint (RFC 7638) of that public key, so the user proves possession of a key to a Relying
Party without anyone having registered or issued an identifier for them.

Each OS is implemented in its own default language, and every implementation is checked against
one shared Relying Party.

## What this produces

- An SDK for using SIOP, with documentation
- A sample app that actually works

## Pure and applied examples

The implementations listed under Status are the **pure example implementation**: OpenID Connect
Core 1.0 Section 7 and nothing else, with claims and Aggregated Claims as Core defines them.
Conformance is judged on this alone.

**Applied examples** build on the pure one and add a platform's own guarantees to solve a concrete
problem — an App Clip as an entry that needs no install, or App Attest and Key Attestation to let the
RP check which app answered a request sent to `openid:`, a scheme the OS does not reserve for any
app. They live under `applied/` and are not part of any OpenID specification. The attestation
scheme is called **Attested SIOP**: a pure self-issued ID Token plus one claim proving which app
answered. Why the line is drawn
here is in [0016](docs/decisions/0016-pure-and-applied-examples.md).

## How this relates to SIOPv2 and OpenID4VP

All three let a wallet on the user's device answer a Relying Party. They differ in what the answer
proves and in what they ask of the platform.

| | This project (Core Section 7) | SIOPv2 | OpenID4VP |
|---|---|---|---|
| Status | Final (part of OpenID Connect Core 1.0) | Draft | Final (1.0) |
| What the answer proves | Possession of a key; the subject is its thumbprint | Possession of a key, or control of a DID | Credentials an issuer signed, held by the wallet |
| Issuer of the ID Token | `https://self-issued.me` | The subject itself (`iss` = `sub`) | Not an ID Token: a `vp_token` with the credentials |
| Values a third party vouches for | Aggregated Claims inside the ID Token (Core 5.6.2) | Aggregated or Distributed Claims (Core 5.6.2), or OpenID4VP ([Section 1.2](https://openid.net/specs/openid-connect-self-issued-v2-1_0.html#section-1.2)) | The point of the protocol |
| Selective disclosure | No | No | Yes (SD-JWT VC, mdoc) |
| Reaching the wallet | `openid:`; the OS does not guarantee which app opens it | `openid:` or a wallet's own https URL, found by discovery | Same choices, or the browser's Digital Credentials API |
| Same device, wrong app answers | Covered by Attested SIOP, attestation of the app that answered, as an applied example ([0018](docs/decisions/0018-request-leg-covered-by-attestation.md)) | Covered by a claimed https endpoint, at the cost of discovery | The Digital Credentials API lets the browser pick the wallet |
| Cross-device relay | Not covered by the protocol | Not covered by the protocol | The Digital Credentials API binds the response to the requesting origin |

**Against SIOPv2**, this project keeps Core Section 7's messages unchanged. SIOPv2 is a broader
design: subjects that can be DIDs, cross-device flows, wallet metadata and discovery. It addresses
the `openid:` weakness by letting a wallet claim an https URL, which needs a domain per wallet and
an RP that knows which one to call. This project addresses it instead by having the RP check which
app answered, so an RP that knows nothing of the extra claim still verifies a pure self-issued ID
Token.

**Against OpenID4VP**, the two answer different questions. OpenID4VP presents attributes an issuer
signed; there is no answer without an issuer. Here the core is an identifier that needs no issuer
at all, and an issuer-signed value can travel beside it as an Aggregated Claim when one exists.
What OpenID4VP does and this project does not: selective disclosure, holder binding of each
credential, and, through the Digital Credentials API, protection against a request relayed to
another device. This project's answer to that relay is limited to the same device: the state the
App Clip keeps.

**Against existing implementations.** The SIOP libraries in use today implement SIOPv2, usually
together with OpenID4VP: [Sphereon SIOP-OpenID4VP](https://www.npmjs.com/package/@sphereon/did-auth-siop)
(TypeScript, wallet and verifier) and its forks, and
[affinidi_siopv2](https://docs.rs/affinidi-siopv2/latest/affinidi_siopv2/) (Rust). Their subjects
are mostly DIDs, and they are libraries rather than apps. DIF's
[did-siop-browser-ext](https://github.com/decentralized-identity/did-siop-browser-ext) runs the
Self-Issued OP as a browser extension, which avoids the `openid:` question altogether, again with DID
subjects. Implementations of Core Section 7 itself are hard to find. This project differs in taking
Core Section 7 as it is, using the JWK thumbprint as the subject with no DID to resolve, and shipping
an app per OS that is checked against a shared RP and against the other implementations.

**Against wallet attestation in OpenID4VC.** The closest idea elsewhere is the Wallet Attestation
of [HAIP 1.0](https://openid.net/specs/openid4vc-high-assurance-interoperability-profile-1_0.html),
which OpenID4VCI uses through OAuth 2.0 Attestation-Based Client Authentication. It differs in two
ways. It is shown to an issuer when credentials are issued, not to an RP when the user signs in.
And it is a JWT the wallet provider's backend signs after checking the platform's integrity, so the
wallet provider takes part in every attestation. Here the SIOP app passes the platform's own
attestation to the RP, which checks it against Apple's or Google's roots, and no operator stands in
between ([0018](docs/decisions/0018-request-leg-covered-by-attestation.md)).

**What Attested SIOP still depends on.** "No operator in between" means no operator besides the
platform vendor. Apple and Google remain:

| | iOS (App Attest) | Android (Key Attestation) |
|---|---|---|
| Trust root | Apple | Google |
| A server per authentication | Apple's, when an attestation is made; assertions are made on the device | None; with Remote Key Provisioning the device fetches its certificates from Google from time to time |
| What the RP needs to verify | Apple's root | Google's roots and Google's revocation list |
| Google Play services | — | Not needed (Play Integrity is not used) |

The vendor already controls the device's OS and key store, so attestation adds no new party to
trust; it makes an existing one visible to the RP. It does hand the vendor a gatekeeper's power over
which devices an RP can accept, which is what the criticism of attestation in Europe's identity
wallets is about. This project keeps that power from becoming a requirement: attestation is an
applied example the RP opts into, the pure example depends on neither vendor, and an RP can choose
what to accept.

## What it is supposed to do

Behaviour the apps promise, and what counts as acceptance, lives in [docs/specs/](docs/specs/)
rather than here: identity management and selection, what the user must see before anything is
signed, and making every protocol parameter and its origin legible on both sides. The iOS app
builds the SIOP app's part of it; each specification says where each platform stands.

The reasoning behind decisions already made — pairwise keys, the denied Request Object, the
browser-only verification — is kept as numbered records in [docs/decisions/](docs/decisions/),
indexed by a coding-agent skill so that a task loads only the records it touches.

An interactive [HTML UI mock](rp/public/mock.html) demonstrates identity management, identity
selection, the response preview, and the RP's side-by-side parameter checks. Open the file in a
browser, or visit `/mock.html` on the test RP. It uses temporary in-memory keys and real WebCrypto
operations, without contacting an external RP. Reloading clears the identities. The mock itself is
a demonstration, not an interoperability test. The iOS and Android apps implement its SIOP side and
the test RP its RP side.

## Status

Implementations are taken in the order below. Each OS uses its default language first;
cross-platform languages are optional additions.

| Order | | Language | State |
|---|---|---|---|
| 1 | [ios/](ios/) | Swift | ✅ SIOPKit (core) + SIOPApp (receives `openid:`) |
| 2 | [android/](android/) | Kotlin | ✅ siopkit (core) + app (receives `openid:`) |
| 3 | `cross_platform/flutter/` | Dart | Not started |
| 4 | `windows/` | C# | Not started |
| 5 | `macos/` | Swift | Not started |
| 6 | `cross_platform/rust/` | Rust | Not started |
| 7 | `linux/` | — | Not started |
| — | [rp/](rp/) | JavaScript | ✅ Test Relying Party shared by every implementation |

## What the spec asks for

| Section | Requirement |
|---|---|
| 7.1 Discovery | Static metadata; `authorization_endpoint` is `openid:` and the signing algorithm is RS256 |
| 7.2 Registration | There is no registration step, so the RP uses its redirect URI as the `client_id` |
| 7.3 Request | The authentication request arrives on `openid://` |
| 7.4 Response | `iss` is `https://self-issued.me` and `sub` is the thumbprint of `sub_jwk` |
| 7.5 Validation | The RP checks iss, sub, sub_jwk, the signature, aud and nonce |

## Running it

```
# Start the test RP (http://localhost:8080/)
python3 rp/serve.py

# iOS: SIOPKit unit tests
cd ios/SIOPKit && swift test

# iOS: the app and its end-to-end test (needs the RP running)
cd ios/SIOPApp && xcodegen generate
xcodebuild -project SIOPApp.xcodeproj -scheme SIOPApp \
  -destination 'platform=iOS Simulator,name=iPhone 17' test

# The RP's verification logic (Node only)
cd rp && node --test
```

Pick a simulator that your Xcode actually has; `iPhone 17` is only an example.

## How agreement between implementations is established

The more implementations there are, the easier it is for each to stay self-consistently wrong.
To prevent that, verification is always handed to a *different* implementation than the one that
produced the token.

- `rp/test/verify.test.mjs` — JavaScript verifies a real ID Token signed by Swift (SIOPKit). The
  token is committed as a fixture, so the suite runs without a Swift toolchain
- `rp/test/cross-implementation.test.mjs` — the same checks against whatever the *current* Swift
  build produces, so a stale fixture cannot hide an interoperability regression. Skipped
  automatically where SIOPKit cannot be built
- `ios/SIOPApp/UITests/EndToEndRPTests.swift` — drives the RP in Safari, hands the request to the
  app, and follows the issued token through to the RP verifying it
- `ios/SIOPKit`'s `siop-issue` CLI prints a token for any request. When adding an implementation
  in another language, feeding this output to your own verifier is the place to start

A new implementation counts as minimally conformant once authentication succeeds against the RP
in `rp/`.

## Before pushing

```
tools/install-hooks.sh
```

Installs a pre-push hook with the following policy:

| Push origin | Review |
|---|---|
| Claude Code | Codex adversarial review; approval required |
| Codex | No review (neither ordinary nor adversarial) |

The hook detects Codex through `CODEX_THREAD_ID` or `CODEX_SESSION_ID`, and Claude Code through
[`CLAUDECODE=1`](https://code.claude.com/docs/en/env-vars). An explicit `PUSH_AGENT` takes
precedence. From a plain terminal, or when nested agents leave both sets of markers, specify
which policy to apply:

```sh
PUSH_AGENT=codex git push   # No review
PUSH_AGENT=claude git push # Codex reviews
```

Unknown or ambiguous origins are refused. These markers select a policy, not establish
commit authorship. Codex-originated pushes log the skip and do not require a companion plugin.
Deletions and unchanged refs need no review or origin detection.

For Claude-originated pushes, only a successful Codex review with a structured `approve`
verdict allows the push. Failed runs, unparseable results, and a missing reviewer block it.
The reviewer compares a base against the checked-out HEAD, so this review path accepts only
fast-forward changes at HEAD, and new branches with a baseline advertised by the destination.
`tools/test-pre-push.sh` checks the routing, skips, and review gate against a scratch repository
with the reviewer stubbed.

The hook drives the local Codex CLI under your own credentials, so the review cannot run in CI
and only guards machines where the hook is installed. Hooks are not cloned; run the installer
once per clone. Override a single push deliberately with `git push --no-verify`.

Nothing in the gate is specific to this project. To use it elsewhere, copy `tools/hooks/`,
`tools/install-hooks.sh` and `tools/test-pre-push.sh`; the scripts require git, node and sh.
The Claude-originated review path also needs the authenticated Codex CLI and its companion
plugin. Companion lookup uses `CODEX_COMPANION` first, then `codex.companion` in Git config,
otherwise the newest installed version under
`~/.claude/plugins/cache/openai-codex/codex/*/scripts/codex-companion.mjs`.

## Documentation

English and Japanese are both supported. Every directory that documents itself carries
`README.md` and `README.ja.md`, and each links to the other. English is the canonical version:
change it first, and change the Japanese in the same commit — never one alone.

```
python3 tools/check-docs.py
```

Whether a translation says the same thing is a human judgement, but the ways a pair falls apart
are mechanical, so they are checked and enforced in CI: a missing counterpart, a section added on
one side only, a missing language switcher, a dead relative link.

Configuration for a coding agent is not documentation and is not part of this — a local
`CLAUDE.md` is ignored and `.claude/` is skipped, the way `.gitignore` and `project.yml` are not
translated either. The specifications under `docs/specs/` are documentation, and are checked like
the rest.
