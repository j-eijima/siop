import assert from "node:assert/strict";
import { existsSync, readFileSync } from "node:fs";
import { describe, it } from "node:test";

import {
  APPLE_APP_ATTESTATION_ROOTS,
  ATTESTATION_CLAIM,
  GOOGLE_HARDWARE_ATTESTATION_ROOTS,
  androidAttestationChallenge,
  appleAssertionClientDataHash,
  appleAttestationClientDataHash,
  base64Decode,
  decodeCBOR,
  hex,
  parseCertificate,
  readDER,
  childrenDER,
  verifyCertificateSignature,
  verifyAttestationClaim,
  verifyWithAttestation,
} from "../attestation-verify.js";
import { AUD, NONCE, NOW, PACKAGE, SIGNING_CERT, SUB, APP_ID, androidFixture, appleFixture, cbor, signIDToken } from "./build.mjs";

const checkFor = (result, id) => result.checks.find((check) => check.id === id);
const failing = (result) => result.checks.filter((check) => !check.ok).map((check) => check.id);

/// Exactly these checks fail, and every other one passes.
function assertFails(result, ...ids) {
  assert.deepEqual(failing(result).sort(), [...ids].sort(), JSON.stringify(result.checks, null, 1));
  assert.equal(result.ok, ids.length === 0);
}

describe("client data of the claim contract (applied/README.md)", () => {
  it("matches the shared test vector", async () => {
    assert.equal(hex(await appleAttestationClientDataHash(AUD, SUB)), "898f3a6d1d32980fafb60f6fd498b2421679ff61b8d5d6f01a91c6bda3be8d4c");
    assert.equal(hex(await appleAssertionClientDataHash(AUD, SUB, NONCE)), "b030305b63de2e4549fa186267d18e136c4f9be0f891cc9f9713bd18eaa51b4f");
    assert.equal(hex(await androidAttestationChallenge(AUD, SUB, NONCE)), "b030305b63de2e4549fa186267d18e136c4f9be0f891cc9f9713bd18eaa51b4f");
  });
});

describe("decoders", () => {
  it("round-trips the CBOR App Attest uses", () => {
    const value = decodeCBOR(cbor(new Map([["fmt", "apple-appattest"], ["n", -7], ["big", 70000], ["a", [Uint8Array.of(1, 2)]]])));
    assert.equal(value.get("fmt"), "apple-appattest");
    assert.equal(value.get("n"), -7);
    assert.equal(value.get("big"), 70000);
    assert.deepEqual(value.get("a")[0], Uint8Array.of(1, 2));
    assert.throws(() => decodeCBOR(Uint8Array.of(0x62, 0x61)), /truncated/);
  });

  it("rejects a truncated million-element array before attempting to read any element", () => {
    // 1,048,576 elements, followed by an unsupported item. A decoder that
    // starts allocating/reading first reports unsupported, rather than truncated.
    const input = Uint8Array.of(0x9a, 0, 0x10, 0, 0, 0xff);
    const start = performance.now();
    assert.throws(() => decodeCBOR(input), /cbor: truncated/);
    assert.ok(performance.now() - start < 1000, "length rejection must be immediate");
  });

  for (const [name, header] of [["map", 0xba], ["bytes", 0x5a], ["text", 0x7a]]) {
    it(`rejects oversized CBOR ${name} before reading its contents`, () => {
      assert.throws(() => decodeCBOR(Uint8Array.of(header, 0, 0x10, 0, 0, 0xff)), /cbor: truncated/);
    });
  }

  it("requires at least two remaining bytes per map entry", () => {
    assert.throws(() => decodeCBOR(Uint8Array.of(0xa2, 0xff, 0, 0)), /cbor: truncated/);
  });

  for (const [name, prefix] of [["array", [0x81]], ["map", [0xa1, 0]], ["tag", [0xc0]]]) {
    it(`bounds CBOR ${name} nesting`, () => {
      const nested = (depth) => Uint8Array.from([...Array(depth).fill(prefix).flat(), 0]);
      decodeCBOR(nested(32));
      assert.throws(() => decodeCBOR(nested(33)), /cbor: too deep/);
    });
  }

  it("bounds DER lengths by the input and enclosing content", () => {
    assert.throws(() => readDER(Uint8Array.of(4, 0x83, 0x10, 0, 0)), /der: truncated/);
    assert.throws(() => readDER(Uint8Array.of(4, 1, 0), 0, 2), /der: truncated/);
    assert.throws(() => readDER(Uint8Array.of(4, 1), 0, 3), /der: invalid bounds/);
    assert.throws(() => childrenDER(readDER(Uint8Array.of(0x30, 2, 4, 1))), /der: truncated/);
    assert.deepEqual(readDER(Uint8Array.of(4, 1, 7).buffer).content, Uint8Array.of(7));
  });

  it("accepts base64 and base64url alike", () => {
    assert.deepEqual(base64Decode("+/8="), Uint8Array.of(0xfb, 0xff));
    assert.deepEqual(base64Decode("-_8"), Uint8Array.of(0xfb, 0xff));
  });
});

describe("embedded production roots", () => {
  it("are the ones listed, by fingerprint", async () => {
    assert.equal(APPLE_APP_ATTESTATION_ROOTS.length, 1);
    assert.equal(GOOGLE_HARDWARE_ATTESTATION_ROOTS.length, 6);
    const fingerprints = await Promise.all([...APPLE_APP_ATTESTATION_ROOTS, ...GOOGLE_HARDWARE_ATTESTATION_ROOTS]
      .map(async (pem) => hex(new Uint8Array(await crypto.subtle.digest("SHA-256", parseCertificate(pem).der)))));
    assert.deepEqual(fingerprints, [
      "1cb9823ba28ba6ad2d33a006941de2ae4f513ef1d4e831b9f7e0fa7b6242c932",
      "cedb1cb6dc896ae5ec797348bce9286753c2b38ee71ce0fbe34a9a1248800dfc",
      "6d9db4ce6c5c0b293166d08986e05774a8776ceb525d9e4329520de12ba4bcc0",
      "186b2e7eeb8d5b6a644fb6cf26d03ffed25c803da1fb7791d798dac390c4ae28",
      "c1984a3ef45c1e2a918551de10603c86f7051b2249c4891cae3230eabd0c97d5",
      "1ef1a04b8ba58ab94589ac498c8982a783f24ea7307e0159a0c3a73b377d87cc",
      "ab6641178a36e179aa0c1cdddf9a16eb45fa20943e2b8cd7c7c05c26cf8b487a",
    ]);
  });

  it("each self-signature verifies, ML-DSA-87 where the runtime has it", async () => {
    for (const pem of [...APPLE_APP_ATTESTATION_ROOTS, ...GOOGLE_HARDWARE_ATTESTATION_ROOTS]) {
      const cert = parseCertificate(pem);
      let verified;
      try {
        verified = await verifyCertificateSignature(cert, cert);
      } catch (error) {
        if (cert.keyOID !== "2.16.840.1.101.3.4.3.19") throw error;
        continue; // no ML-DSA in this runtime's WebCrypto
      }
      assert.equal(verified, true, cert.serial);
    }
  });
});

describe("the claim itself", () => {
  it("fails format when absent or unknown", async () => {
    assertFails(await verifyAttestationClaim({ aud: AUD, sub: SUB }), "format");
    assertFails(await verifyAttestationClaim({ aud: AUD, sub: SUB, [ATTESTATION_CLAIM]: { fmt: "tpm" } }), "format");
  });
});

describe("apple-appattest", () => {
  const options = (root, extra = {}) => ({ now: NOW, roots: { apple: [root] }, apple: { appIds: [APP_ID], ...extra } });

  it("passes every check for a genuine response", async () => {
    const { payload, root } = await appleFixture();
    const result = await verifyAttestationClaim(payload, options(root));
    assertFails(result);
    assert.deepEqual(result.checks.map((c) => c.id), ["format", "chain", "root", "validity", "identity", "key", "app", "device", "response"]);
    assert.equal(checkFor(result, "app").actual, APP_ID);
  });

  it("fails root against Apple's real root", async () => {
    const { payload } = await appleFixture();
    assertFails(await verifyAttestationClaim(payload, { now: NOW, apple: { appIds: [APP_ID] } }), "root");
  });

  it("fails root against another root", async () => {
    const { payload } = await appleFixture();
    const { root: other } = await appleFixture();
    assertFails(await verifyAttestationClaim(payload, options(other)), "root");
  });

  it("fails app for an App ID the RP does not accept", async () => {
    const { payload, root } = await appleFixture({ appId: "ZZZZZ99999.jp.example.impostor" });
    // The assertion's rpIdHash is the impostor's too, so the response fails with it.
    assertFails(await verifyAttestationClaim(payload, options(root)), "app", "response");
  });

  it("fails response when the assertion names another App ID", async () => {
    const { payload, root } = await appleFixture({ assertionAppId: "ZZZZZ99999.jp.example.impostor" });
    const result = await verifyAttestationClaim(payload, options(root));
    assertFails(result, "response");
    assert.equal(checkFor(result, "response").actual.note, "rpIdHash");
  });

  it("fails identity when the attestation was made for another RP", async () => {
    const { payload, root } = await appleFixture({ aud: "https://other.example.com/cb" });
    assertFails(await verifyAttestationClaim(payload, options(root)), "identity");
  });

  it("fails identity when the attestation is lifted to another subject", async () => {
    const { payload, root } = await appleFixture();
    assertFails(await verifyAttestationClaim({ ...payload, sub: "another-subject" }, options(root)), "identity", "response");
  });

  it("fails response for a tampered assertion", async () => {
    const { payload, root } = await appleFixture({ tamperAssertion: true });
    const result = await verifyAttestationClaim(payload, options(root));
    assertFails(result, "response");
  });

  it("fails response for an assertion made for another nonce", async () => {
    const { payload, root } = await appleFixture({ assertionNonce: "replayed" });
    const result = await verifyAttestationClaim(payload, options(root));
    assertFails(result, "response");
    assert.equal(checkFor(result, "response").actual.note, "invalidSignature");
  });

  it("fails response for a zero assertion counter", async () => {
    const { payload, root } = await appleFixture({ assertionCounter: 0 });
    assertFails(await verifyAttestationClaim(payload, options(root)), "response");
  });

  it("fails key when key_id is not the leaf key's hash", async () => {
    const { payload, root } = await appleFixture({ keyId: new Uint8Array(32).fill(1) });
    const result = await verifyAttestationClaim(payload, options(root));
    assertFails(result, "key");
    assert.equal(checkFor(result, "key").actual.note, "keyIdMismatch");
  });

  it("fails device for a development key unless development is allowed", async () => {
    const { payload, root } = await appleFixture({ aaguid: "development" });
    const strict = await verifyAttestationClaim(payload, options(root));
    assertFails(strict, "device");
    assert.equal(checkFor(strict, "device").actual.note, "development");
    assertFails(await verifyAttestationClaim(payload, options(root, { allowDevelopment: true })));
  });

  it("fails validity for an expired leaf", async () => {
    const { payload, root } = await appleFixture({ leafNotAfter: NOW - 60 });
    assertFails(await verifyAttestationClaim(payload, options(root)), "validity");
  });

  it("fails format for an undecodable attestation", async () => {
    const { payload, root } = await appleFixture();
    payload[ATTESTATION_CLAIM] = { ...payload[ATTESTATION_CLAIM], attestation: "AAAA" };
    assertFails(await verifyAttestationClaim(payload, options(root)), "format");
  });
});

describe("android-key", () => {
  const apps = [{ packageName: PACKAGE, signingCertSha256: [SIGNING_CERT.toUpperCase()] }];
  const options = (root, extra = {}) => ({ now: NOW, roots: { android: [root] }, android: { revokedSerials: [], apps, ...extra } });

  for (const [rootKind, leafKind] of [["RSA", "P-256"], ["P-384", "P-256"], ["RSA", "RSA"]]) {
    it(`passes every check for a genuine response (${rootKind} root, ${leafKind} leaf)`, async () => {
      const { payload, root } = await androidFixture({ rootKind, leafKind });
      const result = await verifyAttestationClaim(payload, options(root));
      assertFails(result);
      assert.deepEqual(result.checks.map((c) => c.id), ["format", "chain", "root", "validity", "revocation", "app", "identity", "device"]);
      assert.equal(checkFor(result, "app").actual, PACKAGE);
    });
  }

  it("reads every attestation version in use", async () => {
    for (const version of [1, 2, 3, 4, 100, 200, 300, 400, 500]) {
      const { payload, root } = await androidFixture({ description: { version } });
      const result = await verifyAttestationClaim(payload, options(root));
      assertFails(result);
      assert.equal(checkFor(result, "format").actual.attestationVersion, version);
    }
  });

  it("fails root against Google's real roots", async () => {
    const { payload } = await androidFixture();
    assertFails(await verifyAttestationClaim(payload, { now: NOW, android: { revokedSerials: [], apps } }), "root");
  });

  it("fails root against another root", async () => {
    const { payload } = await androidFixture();
    const { root: other } = await androidFixture();
    assertFails(await verifyAttestationClaim(payload, options(other)), "root");
  });

  it("fails chain when a certificate is not signed by the next", async () => {
    const { payload, root } = await androidFixture();
    const { payload: other } = await androidFixture();
    payload[ATTESTATION_CLAIM].x5c[1] = other[ATTESTATION_CLAIM].x5c[1];
    const result = await verifyAttestationClaim(payload, options(root));
    assert.ok(failing(result).includes("chain"));
    assert.equal(checkFor(result, "chain").actual.note, "brokenAt");
  });

  it("fails revocation for a revoked serial, matched as Google lists it", async () => {
    const { payload, root } = await androidFixture({ intermediateSerial: "00abc1234f" });
    assertFails(await verifyAttestationClaim(payload, options(root, { revokedSerials: ["abc1234f"] })), "revocation");
    assertFails(await verifyAttestationClaim(payload, options(root, { revokedSerials: new Set(["0ABC1234F"]) })), "revocation");
    assertFails(await verifyAttestationClaim(payload, options(root, { revokedSerials: ["abc12340"] })));
  });

  it("fails app for another package", async () => {
    const { payload, root } = await androidFixture({ description: { packageName: "jp.example.impostor" } });
    assertFails(await verifyAttestationClaim(payload, options(root)), "app");
  });

  it("fails app for the right package signed with another certificate", async () => {
    const { payload, root } = await androidFixture({ description: { signingCert: "b2".repeat(32) } });
    assertFails(await verifyAttestationClaim(payload, options(root)), "app");
  });

  it("fails identity for a key made for another RP", async () => {
    const { payload, root } = await androidFixture({ aud: "https://other.example.com/cb" });
    assertFails(await verifyAttestationClaim(payload, options(root)), "identity");
  });

  it("accepts a throwaway leaf different from sub_jwk", async () => {
    const { payload, root } = await androidFixture({ otherSubJwk: true });
    assertFails(await verifyAttestationClaim(payload, options(root)));
  });

  for (const field of ["aud", "sub", "nonce"]) {
    it(`rejects the challenge for wrong ${field}`, async () => {
      const { payload, root } = await androidFixture();
      payload[field] += "wrong";
      assertFails(await verifyAttestationClaim(payload, options(root)), "identity");
    });
  }

  for (const value of [undefined, null]) {
    it(`fails closed for revokedSerials=${value}`, async () => {
      const { payload, root } = await androidFixture();
      const result = await verifyAttestationClaim(payload, options(root, { revokedSerials: value }));
      assertFails(result, "revocation");
      assert.equal(checkFor(result, "revocation").actual.note, "noStatusList");
    });
  }

  it("requires an explicitly supplied status list, even if empty", async () => {
    const { payload, root } = await androidFixture();
    const config = options(root);
    delete config.android.revokedSerials;
    assertFails(await verifyAttestationClaim(payload, config), "revocation");
    config.android.revokedSerials = [];
    assertFails(await verifyAttestationClaim(payload, config));
  });

  for (const [title, description] of [
    ["unverified boot", { bootState: 2 }],
    ["self-signed boot", { bootState: 1 }],
    ["an unlocked bootloader", { deviceLocked: false }],
    ["software security level", { securityLevel: 0 }],
    ["a root of trust only in the software list", { rootOfTrustIn: "software" }],
  ]) {
    it(`fails device for ${title}`, async () => {
      const { payload, root } = await androidFixture({ description });
      assertFails(await verifyAttestationClaim(payload, options(root)), "device");
    });
  }

  it("passes device for StrongBox", async () => {
    const { payload, root } = await androidFixture({ description: { securityLevel: 2 } });
    const result = await verifyAttestationClaim(payload, options(root));
    assertFails(result);
    assert.equal(checkFor(result, "device").actual.securityLevel, "StrongBox");
  });

  it("fails format when the KeyDescription nearest the root is not the leaf's", async () => {
    const { payload, root } = await androidFixture({ extensionInIntermediate: true });
    const result = await verifyAttestationClaim(payload, options(root));
    assert.deepEqual(failing(result), ["format"]);
    assert.equal(checkFor(result, "format").actual.note, "extensionNotInLeaf");
  });

  it("checks intermediate validity", async () => {
    const { payload, root } = await androidFixture({ intermediateNotAfter: NOW - 60 });
    assertFails(await verifyAttestationClaim(payload, options(root)), "validity");
  });

  it("checks factory and RKP chains, including the leaf and root", async () => {
    for (const params of [
      { factoryRoot: true, intermediateNotAfter: NOW - 60 },
      { factoryRoot: true, rkp: true, intermediateNotAfter: NOW - 60 },
      { leafNotAfter: NOW - 60 },
    ]) {
      const { payload, root } = await androidFixture(params);
      assertFails(await verifyAttestationClaim(payload, options(root)), "validity");
    }
    const { payload, root } = await androidFixture();
    const result = await verifyAttestationClaim(payload, options(root));
    assert.equal(checkFor(result, "validity").actual.checked, 3);
  });
});

describe("verifyWithAttestation", () => {
  it("runs Section 7.5 first, then the claim", async () => {
    const { jwkThumbprint } = await import("../../../rp/public/siop-verify.js");
    const { payload, root, identityKeys } = await androidFixture({ tokenSubject: true });
    const idToken = await signIDToken(payload, identityKeys.privateKey, jwkThumbprint);
    const attestationOptions = { now: NOW, roots: { android: [root] }, android: { revokedSerials: [], apps: [{ packageName: PACKAGE, signingCertSha256: [SIGNING_CERT] }] } };
    const result = await verifyWithAttestation(idToken, { audience: AUD, nonce: NONCE, alg: "ES256", now: NOW }, attestationOptions);
    assert.equal(result.selfIssued.ok, true, JSON.stringify(result.selfIssued.checks));
    assertFails(result.attestation);
    assert.equal(result.ok, true);

    const rejected = await verifyWithAttestation(idToken, { audience: AUD, nonce: "another", alg: "ES256", now: NOW }, attestationOptions);
    assert.equal(rejected.ok, false);
    assert.equal(rejected.attestation, null);
  });
});

const REAL = new URL("./fixtures/android-key-emulator.json", import.meta.url);

describe("a real Key Attestation chain from the emulator", () => {
  /// The fixture may hold an ID Token, its payload, or the claim alone.
  function payloadOf(fixture) {
    if (fixture.payload) return fixture.payload;
    const token = fixture.id_token ?? fixture.idToken;
    if (token) return JSON.parse(new TextDecoder().decode(base64Decode(token.split(".")[1])));
    const claim = fixture[ATTESTATION_CLAIM] ?? fixture.claim ?? (fixture.x5c ? { fmt: "android-key", x5c: fixture.x5c } : null);
    return { aud: fixture.aud ?? AUD, sub: fixture.sub ?? SUB, sub_jwk: fixture.sub_jwk, [ATTESTATION_CLAIM]: claim };
  }

  it("passes Section 7.5, parses and chains, and fails only at root and device", {
    skip: !existsSync(REAL) ? "fixture not present"
      : JSON.parse(readFileSync(REAL, "utf8")).perResponseAttestation !== true
        && "stale identity-key fixture; regenerate with -e fixture true (ADB unavailable: sandbox socket permission denied)",
  }, async () => {
    const fixture = JSON.parse(readFileSync(REAL, "utf8"));
    const payload = payloadOf(fixture);
    // Verified at the token's own iat: the chain is short-lived.
    const now = payload.iat ?? NOW;
    // The app is the debug-signed applied build; accept it so that `app`
    // shows the package and digest were read rather than merely not matched.
    const apps = [{ packageName: "jp.co.pendako.siop.applied", signingCertSha256: ["8498f3e88f07b4dd8b51a671d9301d709bd9e974927aeee53d4157fbc54b3d98"] }];
    let result;
    if (fixture.id_token) {
      const both = await verifyWithAttestation(fixture.id_token, { audience: fixture.aud ?? AUD, nonce: fixture.nonce ?? NONCE, alg: "ES256", now }, { now, android: { revokedSerials: [], apps } });
      assert.equal(both.selfIssued.ok, true, JSON.stringify(both.selfIssued.checks));
      result = both.attestation;
    } else {
      result = await verifyAttestationClaim(payload, { now, android: { revokedSerials: [], apps } });
    }
    const shown = JSON.stringify(result.checks, null, 1);
    assert.equal(result.fmt, "android-key", shown);
    // The emulator's root is a Google test root, and its attestation is in
    // software on an unverified, unlocked boot: those two fail, nothing else.
    assertFails(result, "root", "device");
    assert.equal(checkFor(result, "root").actual.note, "untrustedRoot");
    assert.equal(checkFor(result, "identity").actual, hex(await androidAttestationChallenge(payload.aud, payload.sub, payload.nonce)));
    assert.equal(checkFor(result, "format").actual.attestationVersion, 400);
    assert.deepEqual(checkFor(result, "device").actual,
      { note: "device", securityLevel: "Software", verifiedBootState: "Unverified", deviceLocked: false, list: "softwareEnforced" });
  });
});

const APPLE_DEVICE = new URL("./fixtures/apple-appattest-device.json", import.meta.url);

describe("a real App Attest attestation and assertion from a device", () => {
  it("passes Section 7.5 and every attestation check, at the token's iat", { skip: !existsSync(APPLE_DEVICE) && "fixture not present" }, async () => {
    const fixture = JSON.parse(readFileSync(APPLE_DEVICE, "utf8"));
    const payload = JSON.parse(new TextDecoder().decode(base64Decode(fixture.id_token.split(".")[1])));
    // Apple's credential certificate is valid for three days, so the fixture
    // is judged at the moment it was issued.
    const now = payload.iat;
    const result = await verifyWithAttestation(fixture.id_token,
      { audience: fixture.aud, nonce: fixture.nonce, alg: "ES256", now },
      { now, apple: { appIds: ["Y6F7ZC3UBN.jp.co.pendako.siop.applied"], allowDevelopment: true } });
    assert.equal(result.selfIssued.ok, true, JSON.stringify(result.selfIssued.checks));
    assert.equal(result.attestation.fmt, "apple-appattest");
    assert.equal(result.attestation.ok, true, JSON.stringify(result.attestation.checks, null, 1));
  });

  it("is rejected for another app, and in production mode", { skip: !existsSync(APPLE_DEVICE) && "fixture not present" }, async () => {
    const fixture = JSON.parse(readFileSync(APPLE_DEVICE, "utf8"));
    const payload = JSON.parse(new TextDecoder().decode(base64Decode(fixture.id_token.split(".")[1])));
    const now = payload.iat;
    const siop = { audience: fixture.aud, nonce: fixture.nonce, alg: "ES256", now };
    const otherApp = await verifyWithAttestation(fixture.id_token, siop, { now, apple: { appIds: ["Y6F7ZC3UBN.jp.co.pendako.siop"], allowDevelopment: true } });
    assertFails(otherApp.attestation, "app", "response");
    const production = await verifyWithAttestation(fixture.id_token, siop, { now, apple: { appIds: ["Y6F7ZC3UBN.jp.co.pendako.siop.applied"] } });
    assertFails(production.attestation, "device");
  });
});
