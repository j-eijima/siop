---
name: siop-decisions
description: Design decisions already made in the SIOP example implementation and the reasoning behind them, as an index of numbered records. Use before changing key handling, subject derivation, the advertised metadata, the RP's verification path, the cross-implementation test arrangement, platform attestation or App Clip, the push review gate, or the documentation rules — and before proposing something that looks like an obvious improvement, in case it was already decided against.
---

# SIOP — decision records

Reasoning that does not survive in the code. These accumulate as a log, so **read the index below,
then open only the records the current task touches.** The records themselves live in
`docs/decisions/`, numbered in the order they were made; this file is their only index, and
`tools/check-docs.py` fails if a record is missing from it or a row points at nothing.

## Adding and changing records

| Situation | What to do |
|---|---|
| A new decision | A new record, numbered next, and a row here in the same change |
| Not yet pushed through the review gate | A draft. Edit it freely |
| The **Decision** section needs to change | A new record. The old one gains `Superseded by [00NN](…)` under its title and nothing else; its row here stays, marked superseded |
| A factual error in Context or Consequences, or a dead link | Correct it in place, and end the record with `Corrected: YYYY-MM-DD — what changed` |

When unsure, ask whether the change touches the Decision section. If it does, it is a new record.
[0010](docs/decisions/0010-records-appended-facts-corrected.md) says why.

## Index

| # | Decision | Open it when |
|---|---|---|
| [0001](docs/decisions/0001-one-language-per-os.md) | Each OS is implemented in its default language, in a fixed order | Adding an implementation, or proposing a cross-platform framework |
| [0002](docs/decisions/0002-verification-across-implementations.md) | A token is always verified by an implementation other than the one that issued it | Adding or restructuring tests, or adding an implementation |
| [0003](docs/decisions/0003-pairwise-keys-per-rp.md) | *Superseded by 0011.* One signing key per `client_id`, with no migration from the old shared key | Working on the key-per-RP keys the apps take over, or on why there was no migration from the shared key |
| [0004](docs/decisions/0004-keys-created-on-response.md) | A key is created when the user answers, never when a request arrives | Touching the consent screen or when keys are generated |
| [0005](docs/decisions/0005-no-request-object.md) | The metadata says the Request Object is unsupported, both flags explicitly false | Touching the static metadata, or adding `request` / `request_uri` |
| [0006](docs/decisions/0006-rp-verifies-in-the-browser.md) | The RP verifies in the browser; the ID Token never reaches its server | Changing the RP's verification path or adding a server endpoint |
| [0007](docs/decisions/0007-push-reviewed-by-the-other-agent.md) | A push is reviewed by the coding agent that did not write it | Touching `tools/hooks/`, the push gate, or CI |
| [0008](docs/decisions/0008-bilingual-docs-checked-mechanically.md) | Documentation is bilingual, and only its mechanical failures are enforced | Adding documentation, or changing `tools/check-docs.py` |
| [0009](docs/decisions/0009-specs-and-decisions-split.md) | Behaviour lives in `docs/specs/`, reasoning lives here | Deciding where a new document goes |
| [0010](docs/decisions/0010-records-appended-facts-corrected.md) | Records are appended; only their facts are corrected | Changing an existing record, or reversing a decision |
| [0011](docs/decisions/0011-identities-per-rp.md) | An identity is a key for one RP; an RP may have several | Touching identities, key storage, `sub`, or anything about linkability |
| [0012](docs/decisions/0012-english-and-japanese-ui.md) | The apps speak English and Japanese, following the user; tests pin the language | Adding or changing wording in the app or the RP, or writing a test that reads the screen |
| [0013](docs/decisions/0013-rp-reports-its-own-http-redirect.md) | The test RP reports its own http redirect_uri; the loopback exception is for native apps only | Touching the RP's warnings, or wondering why its defaults warn |
| [0014](docs/decisions/0014-rp-hosted-on-cloud-run-with-terraform.md) | The hosted RP is Cloud Run, described in Terraform; Cloud Build makes the image | Touching `rp/deploy/`, the Dockerfile, or how the RP is hosted |
| [0015](docs/decisions/0015-rp-accepts-one-response-per-request.md) | The test RP accepts one response per request; each result page judges once, and redraws never claim | Touching `rp/public/pending.js`, `callback.js`, how the request page records a request, or anything about replay |
| [0016](docs/decisions/0016-pure-and-applied-examples.md) | The pure example stays inside Core §7; App Clip and attestation are applied examples under `applied/` | Touching `applied/`, App Clip, App Attest, Key Attestation, Aggregated Claims, or anything about which app opens `openid:` |
| [0017](docs/decisions/0017-es256-on-request.md) | ES256 when the RP registers it through `registration`; RS256 otherwise; each identity keeps one algorithm | Touching signing, `sub_jwk`, key generation, Secure Enclave or StrongBox, the metadata, or `registration` |
| [0018](docs/decisions/0018-request-leg-covered-by-attestation.md) | The `openid:` request leg is covered by attesting the app that answered, as an extra claim; `authorization_endpoint` stays `openid:`. *Android binding superseded by 0019* | Touching attestation claims, an https `authorization_endpoint`, or anything about an app seizing `openid:` |
| [0019](docs/decisions/0019-attestation-made-per-response.md) | Attestation is made for each response (Android attests a fresh key; iOS renews its App Attest key before expiry); no revocation list means no pass | Touching how or when attestation is made, its expiry, or the verifier's revocation check |
