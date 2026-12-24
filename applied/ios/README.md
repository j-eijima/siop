# Applied examples — iOS

**English** | [日本語](README.ja.md)

The iOS side of the [applied examples](../README.md): an RP that runs as an App Clip, and a SIOP
app that proves in each response which app it is. The Xcode project is generated from
`project.yml` by XcodeGen.

## Targets

| Target | Bundle ID | What it is |
|---|---|---|
| `SIOPAppliedIdP` | `jp.co.pendako.siop.applied` | SIOPApp with the `apple-appattest` attestation claim |
| `SIOPAppliedRP` | `jp.co.pendako.siop.rp` | The full app an App Clip needs; it only says what it is |
| `SIOPAppliedRPClip` | `jp.co.pendako.siop.rp.Clip` | The RP's App Clip: sends the request to `openid:` and verifies the response |
| `SIOPAppliedIdPProbe` | `jp.co.pendako.siop.probe` | Tries, on a real device, what a SIOP app could show an RP about itself |

`auth-sequence.mmd` (rendered as `auth-sequence.png`) sketches the whole flow.

## The attesting SIOP app

`SIOPAppliedIdP` compiles [SIOPApp](../../ios/README.md)'s sources and string catalog unchanged,
all but the file holding its `@main`. Its own `@main` in `AppliedIdP/` gives the session an
`AppAttestClaims`, which adds the claim [the contract](../README.md#the-claim) defines; with no
provider SIOPApp signs exactly what Section 7.4 defines. The claim is gathered before signing and
signed inside the ID Token ([0018](../../docs/decisions/0018-request-leg-covered-by-attestation.md)).

- **One App Attest key per identity.** The first time an identity answers, a key is made
  (`DCAppAttestService.generateKey`) and attested over the attestation client data hash. Its key
  ID and attestation object are kept in the Keychain, one item per identity keyed by the
  identity's id, on this device only
- **Before reuse**, parse every `x5c` certificate in the stored CBOR object. If any is expired,
  not yet valid, within one day of expiry, or unreadable, generate and attest a new App Attest key
  and replace its stored record. The identity signing key and `sub` never change (ADR 0019)
- **Every response** carries that key ID and attestation, and an assertion made now over the
  assertion client data hash, which covers `aud`, `sub` and `nonce`
- **A key App Attest no longer knows** — after the app is reinstalled, say, when the Keychain
  outlives it — is replaced once with a new, newly attested key
- **Deleting an identity** removes its record. App Attest has no call to delete the key itself;
  it is never used again
- **Where App Attest is not supported**, as on the simulator, the claim is left out, the consent
  screen's preview says so, and a log line is written. The response is still sent, as a pure
  self-issued ID Token, which an RP that requires the claim rejects. Any other App Attest error
  stops the response and is shown

The entitlement `com.apple.developer.devicecheck.appattest-environment` is `development`, so the
`aaguid` is `appattestdevelop`. The preview line is English only; it is not in the string catalog
the app shares with SIOPApp.

### Only one of SIOPApp and SIOPAppliedIdP at a time

Both register `openid:`, and iOS does not define which app opens a scheme two apps register. Install
only one of them on a device.

## Building and testing

```
xcodegen generate
xcodebuild -project SIOPApplied.xcodeproj -scheme SIOPAppliedIdP \
  -destination 'platform=iOS Simulator,name=iPhone 17' test
```

The other schemes build the same way. `SIOPAppliedIdPTests` pins the client data hashes to the test
vector every implementation must agree on, checks the claim's members, and round-trips the stored
key record. Synthetic certificate/CBOR tests cover expiry, the one-day boundary, intermediate
expiry, and malformed data without live App Attest calls. App Attest itself works only on a real device, so the attestation and assertion are not
exercised by any test.
