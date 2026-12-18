// ES256, which a request asks for in registration (Section 7.2.1,
// docs/decisions/0017). The tokens are made here with Node's WebCrypto, so the
// key types and algorithms the implementations do not issue can be tried too:
// an EC key where RS256 was asked for, an RSA key where ES256 was, a curve
// other than P-256.

import assert from "node:assert/strict";
import { createHash } from "node:crypto";
import { describe, it } from "node:test";

import { base64urlEncode, canonicalJWK, jwkThumbprint, verifySelfIssuedIDToken } from "../public/siop-verify.js";
import { AUDIENCE, NONCE, checkFor, describeIssuedToken } from "./shared.mjs";

const encode = (value) => new TextEncoder().encode(value);
const part = (value) => base64urlEncode(encode(JSON.stringify(value)));
const NOW = 1_800_000_000;

const KEYS = {
  ES256: { name: "ECDSA", namedCurve: "P-256" },
  ES384: { name: "ECDSA", namedCurve: "P-384" },
  RS256: { name: "RSASSA-PKCS1-v1_5", modulusLength: 2048, publicExponent: new Uint8Array([1, 0, 1]), hash: "SHA-256" },
};

/// A key of the kind `kind` names, and its public half as sub_jwk holds it.
async function keyPair(kind) {
  const keys = await crypto.subtle.generateKey(KEYS[kind], true, ["sign", "verify"]);
  const { kty, crv, x, y, n, e } = await crypto.subtle.exportKey("jwk", keys.publicKey);
  const jwk = kty === "EC" ? { kty, crv, x, y } : { kty, n, e };
  return { privateKey: keys.privateKey, jwk, kind };
}

/// A self-issued ID Token signed with `key`, whose header names `alg`. WebCrypto
/// signs ECDSA as raw r ‖ s, which is what JWS carries.
async function issue(key, { alg = "ES256", mutate = () => {} } = {}) {
  const payload = {
    iss: "https://self-issued.me",
    sub: await jwkThumbprint(key.jwk),
    sub_jwk: key.jwk,
    aud: AUDIENCE,
    nonce: NONCE,
    iat: NOW,
    exp: NOW + 300,
  };
  mutate(payload);
  const input = `${part({ alg, typ: "JWT" })}.${part(payload)}`;
  const algorithm = key.kind === "RS256"
    ? { name: "RSASSA-PKCS1-v1_5" }
    : { name: "ECDSA", hash: key.kind === "ES384" ? "SHA-384" : "SHA-256" };
  const signature = new Uint8Array(await crypto.subtle.sign(algorithm, key.privateKey, encode(input)));
  return `${input}.${base64urlEncode(signature)}`;
}

const verify = (idToken, alg) => verifySelfIssuedIDToken(idToken, { audience: AUDIENCE, nonce: NONCE, alg, now: NOW + 1 });

const p256 = await keyPair("ES256");

// The same assertions every implementation's tokens are held to.
describeIssuedToken("Node の WebCrypto が ES256 で署名した ID Token", async () => ({
  idToken: await issue(p256),
  expectedSubject: await jwkThumbprint(p256.jwk),
}), { alg: "ES256" });

describe("ES256 の検証", () => {
  it("ES256 を登録したリクエストへの正しいトークンは全項目を通過する", async () => {
    const result = await verify(await issue(p256), "ES256");
    assert.deepEqual(result.checks.filter((check) => !check.ok), []);
    assert.equal(checkFor(result, "sub_jwk").actual.note, "ecKey");
    assert.equal(checkFor(result, "signature").actual.note, "validSignature");
  });

  // The header says RS256, but the request registered ES256: the token is held
  // to the request, not to what it says of itself.
  it("登録したのと違う alg をヘッダが名乗れば弾かれる", async () => {
    const result = await verify(await issue(p256, { alg: "RS256" }), "ES256");
    assert.equal(result.ok, false);
    assert.equal(checkFor(result, "alg").ok, false);
    assert.equal(checkFor(result, "alg").expected, "ES256");
    assert.equal(checkFor(result, "alg").actual, "RS256");
    assert.equal(checkFor(result, "signature").ok, false);
  });

  it("RS256 を期待するところに EC 鍵が来れば、ヘッダが RS256 を名乗っても弾かれる", async () => {
    const result = await verify(await issue(p256, { alg: "RS256" }), "RS256");
    assert.equal(result.ok, false);
    assert.equal(checkFor(result, "alg").ok, true);
    assert.equal(checkFor(result, "sub_jwk").ok, false);
    assert.equal(checkFor(result, "sub_jwk").expected.note, "rsaKeyMembers");
    assert.equal(checkFor(result, "sub_jwk").actual.note, "ecKey");
    assert.equal(checkFor(result, "signature").actual.note, "badKeyOrAlg");
    // The key still has its thumbprint, so sub is checked on its own.
    assert.equal(checkFor(result, "sub").ok, true);
  });

  it("ES256 を期待するところに RSA 鍵が来れば、ヘッダが ES256 を名乗っても弾かれる", async () => {
    const rsa = await keyPair("RS256");
    const result = await verify(await issue(rsa, { alg: "ES256" }), "ES256");
    assert.equal(result.ok, false);
    assert.equal(checkFor(result, "alg").ok, true);
    assert.equal(checkFor(result, "sub_jwk").ok, false);
    assert.equal(checkFor(result, "sub_jwk").expected.note, "ecKeyMembers");
    assert.equal(checkFor(result, "sub_jwk").actual.note, "rsaKey");
    assert.equal(checkFor(result, "signature").ok, false);
  });

  it("P-256 以外の曲線の鍵は弾かれる", async () => {
    const p384 = await keyPair("ES384");
    const result = await verify(await issue(p384), "ES256");
    assert.equal(result.ok, false);
    assert.equal(checkFor(result, "sub_jwk").ok, false);
    assert.deepEqual(checkFor(result, "sub_jwk").actual, { note: "otherCurve", crv: "P-384" });
    assert.equal(checkFor(result, "signature").ok, false);
  });

  it("署名を書き換えると署名検証に失敗する", async () => {
    const [header, payload, signature] = (await issue(p256)).split(".");
    const bytes = Uint8Array.from(atob(signature.replace(/-/g, "+").replace(/_/g, "/")), (c) => c.charCodeAt(0));
    bytes[10] ^= 0x01;
    const result = await verify(`${header}.${payload}.${base64urlEncode(bytes)}`, "ES256");
    assert.equal(result.ok, false);
    assert.equal(checkFor(result, "signature").ok, false);
    assert.equal(checkFor(result, "signature").actual.note, "invalidSignature");
    assert.equal(checkFor(result, "sub").ok, true);
  });

  // RFC 7518 Section 3.4: R and S side by side, 64 bytes. A DER signature —
  // what many crypto libraries hand back — is a different length.
  it("64 バイトの r ‖ s でない署名は、それと分かる形で弾かれる", async () => {
    const [header, payload] = (await issue(p256)).split(".");
    const der = new Uint8Array(70).fill(0x30);
    const result = await verify(`${header}.${payload}.${base64urlEncode(der)}`, "ES256");
    assert.equal(checkFor(result, "signature").ok, false);
    assert.deepEqual(checkFor(result, "signature").actual, { note: "notRawSignature", length: 70 });
  });

  it("リクエストの記録が無ければ alg・sub_jwk・署名は通らない", async () => {
    const result = await verify(await issue(p256), null);
    assert.equal(result.ok, false);
    assert.equal(checkFor(result, "alg").expected.note, "noRecord");
    assert.equal(checkFor(result, "alg").ok, false);
    assert.equal(checkFor(result, "sub_jwk").ok, false);
    assert.equal(checkFor(result, "signature").ok, false);
  });

  it("Self-Issued OP が署名しないアルゴリズムを登録していれば、どの鍵も通らない", async () => {
    const result = await verify(await issue(p256, { alg: "PS256" }), "PS256");
    assert.equal(result.ok, false);
    assert.equal(checkFor(result, "alg").ok, true);
    assert.deepEqual(checkFor(result, "sub_jwk").expected, { note: "noKeyForAlg", alg: "PS256" });
    assert.equal(checkFor(result, "signature").ok, false);
  });
});

describe("RFC 7638 (EC)", () => {
  it("crv / kty / x / y だけを辞書順に並べた JSON がサムプリントの入力になる", async () => {
    const jwk = { y: "y-value", x: "x-value", kty: "EC", crv: "P-256", kid: "ignored", use: "sig" };
    const canonical = canonicalJWK(jwk);
    assert.equal(canonical, '{"crv":"P-256","kty":"EC","x":"x-value","y":"y-value"}');
    const expected = createHash("sha256").update(canonical).digest("base64url");
    assert.equal(await jwkThumbprint(jwk), expected);
  });

  it("生成した P-256 鍵のサムプリントは、余計なメンバーを足しても変わらない", async () => {
    const { jwk } = p256;
    assert.equal(await jwkThumbprint({ ...jwk, alg: "ES256", kid: "k" }), await jwkThumbprint(jwk));
  });
});
