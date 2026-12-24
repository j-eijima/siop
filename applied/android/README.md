# Applied example — Android

**English** | [日本語](README.ja.md)

The pure Android app ([android/](../../android/README.md)) with
[Key Attestation of the app that answered](../README.md#attested-siop-attestation-of-the-app-that-answered): each
response gets a fresh throwaway P-256 key attested by the Android Keystore, and its ID Token
carries that key's certificate chain as the claim `fmt: "android-key"`. Screens, records and the
protocol are the pure app's, unchanged. Its application ID is `jp.co.pendako.siop.applied`.

## Building

It has its own Gradle build and reuses the pure one's code where it is, so the pure build is
untouched by it:

| Project | What it is |
|---|---|
| `:siopkit` | `android/siopkit` itself, its own build script and sources. Its output goes to `build/siopkit` here |
| `:pure-app` | The pure app's sources, resources and manifest (`android/app/src/main`), built as an Android library |
| `:app` | The applied app: `AppliedApplication`, `KeyAttestation`, and its own name |

There is no wrapper here; the pure build's wrapper runs it, so both use the same Gradle. From this
directory:

```
../../android/gradlew -p . test                          # the challenge and the claim, on the JVM
../../android/gradlew -p . assembleDebug
../../android/gradlew -p . :app:connectedDebugAndroidTest  # needs a running emulator or device
```

Both the pure and the applied app open `openid:`. **Install only one of them at a time**: with
both installed, Android asks which app should open the request, or opens either.

## What it adds

The pure app takes two things from its `Application` when that implements `SiopParts`
(`android/app`), and uses its own otherwise:

Identity keys use the pure app's plain generation. The pure extension points remain available.
`AppliedApplication` overrides only response claims:

- **Response claims** — a `ResponseClaims` that returns
  `{"https://github.com/j-eijima/siop/claims/attestation": {"fmt": "android-key", "x5c": [...]}}`,
  the chain from `KeyStore.getCertificateChain` in base64, leaf first. It is gathered before the
  token is signed, so it is signed with the rest; siopkit refuses an additional claim that would
  replace one the token sets itself

The extension signature is
`suspend fun ResponseClaims.claims(request: AuthorizationRequest, identity: SiopIdentity, subject: String): JsonObject`.
The session invokes it on `Dispatchers.IO`, so keystore attestation does not block the consent UI.
While gathering, `Phase.Delivering` shows a busy indicator. Approval resumes on the UI coroutine;
resetting or receiving another request discards the old result (or failure) without delivery.

Each response generates a fresh EC P-256 key, using StrongBox with the pure generator's fallback.
Its challenge is `H( H("siop-assertion") ‖ H(aud) ‖ H(sub) ‖ H(nonce) )`, with SHA-256 and UTF-8.
The throwaway key is deleted after reading its chain, including on failure. A response whose chain
cannot be read is not sent. The identity signing key and `sub` stay unchanged (ADR 0019).

## Tests

- `KeyAttestationTest` (`app/src/test/`) — the challenge for
  `aud = "https://rp.example.com/clip/callback"`,
  `sub = "NzbLsXh8uDCcd-6MNwXF4W_7noWXFZAfHkxZsRGC9Xs"`, `nonce = "n-0S6_WzA2Mj"` is
  `b030305b63de2e4549fa186267d18e136c4f9be0f891cc9f9713bd18eaa51b4f`, the vector the other
  implementations pin; the claim's shape and base64 (not base64url)
- `AttestedIdentityTest` (`app/src/androidTest/`) — through the pure app's session, an ES256 and an
  RS256 identity answer a request; the token passes siopkit's verifier, the leaf's public key differs from
  `sub_jwk`, the chain verifies to its root, the attestation extension (OID
  1.3.6.1.4.1.11129.2.1.17) carries the challenge for `aud`, `sub`, `nonce`, and its application ID names this app

### The fixture for the RP

[`applied/rp/test/fixtures/android-key-emulator.json`](../rp/test/fixtures/android-key-emulator.json)
is a token this app issued on an emulator, for the RP's verifier to be tested against without one.
Its `note` says which device made it, which root the chain ends at, and the security level. To make
it again, with the app's test APK installed by hand so the file is still there to read afterwards:

```
../../android/gradlew -p . assembleDebug assembleDebugAndroidTest
adb install -r -t app/build/outputs/apk/debug/app-debug.apk
adb install -r -t app/build/outputs/apk/androidTest/debug/app-debug-androidTest.apk
adb shell am instrument -w -e fixture true \
  -e class jp.co.pendako.siop.applied.AttestedIdentityTest#exportsAnIssuedTokenAsAFixture \
  jp.co.pendako.siop.applied.test/androidx.test.runner.AndroidJUnitRunner
adb shell run-as jp.co.pendako.siop.applied cat files/android-key-emulator.json
```

It is also written to the log under the tag `SiopFixture`, in pieces. The export marks the new
per-response scheme. Until regenerated, the old identity-key fixture test skips with a reason;
ADB was unavailable in the sandbox when this change was made.

An emulator's chain ends at a Google test root, not a Google attestation root, at the security
level Software and with an unverified boot state. An RP that checks as [applied/README.md](../README.md)
says rejects it unless configured to accept the emulator. The emulator's certificates are short
lived, so a verifier checks the chain at the token's `iat`.

## Not done yet

- A run on a real device, whose chain ends at a Google attestation root
- A release signing key: the application ID an RP accepts names the signing certificate, and this
  is signed with the Android debug key
