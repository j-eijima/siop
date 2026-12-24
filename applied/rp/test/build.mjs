// Builds synthetic App Attest and Key Attestation material for the tests: a
// minimal DER and CBOR encoder, test certificates signed with WebCrypto, and
// whole claims whose every part can be bent to make one check fail.
// Not a test file itself.

import {
  ATTESTATION_CLAIM,
  androidAttestationChallenge,
  appleAssertionClientDataHash,
  appleAttestationClientDataHash,
  sha256,
} from "../attestation-verify.js";

const subtle = globalThis.crypto.subtle;
const encoder = new TextEncoder();

export const AUD = "https://rp.example.com/clip/callback";
export const SUB = "NzbLsXh8uDCcd-6MNwXF4W_7noWXFZAfHkxZsRGC9Xs";
export const NONCE = "n-0S6_WzA2Mj";
export const APP_ID = "ABCDE12345.jp.example.siop";
export const PACKAGE = "jp.example.siop";
export const SIGNING_CERT = "a1".repeat(32);
export const NOW = Date.UTC(2026, 11, 24) / 1000;

export function concat(...parts) {
  const out = new Uint8Array(parts.reduce((sum, part) => sum + part.length, 0));
  let offset = 0;
  for (const part of parts) {
    out.set(part, offset);
    offset += part.length;
  }
  return out;
}

const fromHex = (text) => Uint8Array.from(text.match(/../g), (pair) => parseInt(pair, 16));
const b64 = (bytes) => Buffer.from(bytes).toString("base64");
const b64url = (bytes) => Buffer.from(bytes).toString("base64url");

// ---------------------------------------------------------------- DER

function length(n) {
  if (n < 0x80) return Uint8Array.of(n);
  const bytes = [];
  for (let v = n; v > 0; v = Math.floor(v / 256)) bytes.unshift(v & 0xff);
  return Uint8Array.of(0x80 | bytes.length, ...bytes);
}

function tlv(identifier, content) {
  return concat(identifier, length(content.length), content);
}

/// Identifier octets for a class (0 universal, 2 context), constructed bit
/// and tag number, in the high-tag-number form above 30.
function identifier(cls, constructed, tag) {
  const lead = (cls << 6) | (constructed ? 0x20 : 0);
  if (tag < 31) return Uint8Array.of(lead | tag);
  const digits = [];
  for (let v = tag; v > 0; v = Math.floor(v / 128)) digits.unshift(v & 0x7f);
  return Uint8Array.of(lead | 0x1f, ...digits.map((d, i) => (i < digits.length - 1 ? d | 0x80 : d)));
}

export const der = {
  seq: (...items) => tlv(Uint8Array.of(0x30), concat(...items)),
  set: (...items) => tlv(Uint8Array.of(0x31), concat(...items)),
  int(value) {
    let bytes;
    if (value instanceof Uint8Array) bytes = value;
    else {
      const list = [];
      let v = value;
      do {
        list.unshift(v & 0xff);
        v = Math.floor(v / 256);
      } while (v > 0);
      bytes = Uint8Array.from(list);
    }
    while (bytes.length > 1 && bytes[0] === 0 && !(bytes[1] & 0x80)) bytes = bytes.subarray(1);
    if (bytes[0] & 0x80) bytes = concat(Uint8Array.of(0), bytes);
    return tlv(Uint8Array.of(0x02), bytes);
  },
  enumerated: (value) => tlv(Uint8Array.of(0x0a), Uint8Array.of(value)),
  bool: (value) => tlv(Uint8Array.of(0x01), Uint8Array.of(value ? 0xff : 0)),
  null: () => Uint8Array.of(0x05, 0x00),
  octet: (bytes) => tlv(Uint8Array.of(0x04), bytes),
  bits: (bytes) => tlv(Uint8Array.of(0x03), concat(Uint8Array.of(0), bytes)),
  utf8: (text) => tlv(Uint8Array.of(0x0c), encoder.encode(text)),
  printable: (text) => tlv(Uint8Array.of(0x13), encoder.encode(text)),
  oid(text) {
    const [a, b, ...rest] = text.split(".").map(Number);
    const out = [40 * a + b];
    for (const part of rest) {
      const digits = [];
      for (let v = part; ; v = Math.floor(v / 128)) {
        digits.unshift(v & 0x7f);
        if (v < 128) break;
      }
      out.push(...digits.map((d, i) => (i < digits.length - 1 ? d | 0x80 : d)));
    }
    return tlv(Uint8Array.of(0x06), Uint8Array.from(out));
  },
  time(seconds) {
    const d = new Date(seconds * 1000);
    const p = (n, w = 2) => String(n).padStart(w, "0");
    const body = `${p(d.getUTCMonth() + 1)}${p(d.getUTCDate())}${p(d.getUTCHours())}${p(d.getUTCMinutes())}${p(d.getUTCSeconds())}Z`;
    const year = d.getUTCFullYear();
    return year >= 1950 && year < 2050
      ? tlv(Uint8Array.of(0x17), encoder.encode(p(year % 100) + body))
      : tlv(Uint8Array.of(0x18), encoder.encode(p(year, 4) + body));
  },
  explicit: (tag, inner) => tlv(identifier(2, true, tag), inner),
};

// ---------------------------------------------------------------- CBOR

function head(major, value) {
  if (value < 24) return Uint8Array.of((major << 5) | value);
  if (value < 0x100) return Uint8Array.of((major << 5) | 24, value);
  if (value < 0x10000) return Uint8Array.of((major << 5) | 25, value >> 8, value & 0xff);
  return Uint8Array.of((major << 5) | 26, value >>> 24, (value >> 16) & 0xff, (value >> 8) & 0xff, value & 0xff);
}

export function cbor(value) {
  if (value instanceof Uint8Array) return concat(head(2, value.length), value);
  if (typeof value === "string") {
    const bytes = encoder.encode(value);
    return concat(head(3, bytes.length), bytes);
  }
  if (typeof value === "number") return value >= 0 ? head(0, value) : head(1, -1 - value);
  if (Array.isArray(value)) return concat(head(4, value.length), ...value.map(cbor));
  const entries = value instanceof Map ? [...value] : Object.entries(value);
  return concat(head(5, entries.length), ...entries.flatMap(([k, v]) => [cbor(k), cbor(v)]));
}

// ---------------------------------------------------------------- keys and certificates

export async function keyPair(kind) {
  if (kind === "RSA") {
    return subtle.generateKey(
      { name: "RSASSA-PKCS1-v1_5", modulusLength: 2048, publicExponent: Uint8Array.of(1, 0, 1), hash: "SHA-256" },
      true, ["sign", "verify"]);
  }
  return subtle.generateKey({ name: "ECDSA", namedCurve: kind }, true, ["sign", "verify"]);
}

/// WebCrypto's raw r ‖ s as the DER SEQUENCE X.509 and App Attest carry.
export function ecdsaDER(raw) {
  const half = raw.length / 2;
  return der.seq(der.int(raw.subarray(0, half)), der.int(raw.subarray(half)));
}

const SIGNATURE = {
  "P-256": { oid: "1.2.840.10045.4.3.2", hash: "SHA-256" },
  "P-384": { oid: "1.2.840.10045.4.3.3", hash: "SHA-384" },
  RSA: { oid: "1.2.840.113549.1.1.11", hash: "SHA-256" },
};

const kindOf = (key) => (key.algorithm.name === "ECDSA" ? key.algorithm.namedCurve : "RSA");

async function sign(privateKey, data) {
  const kind = kindOf(privateKey);
  if (kind === "RSA") return new Uint8Array(await subtle.sign({ name: "RSASSA-PKCS1-v1_5" }, privateKey, data));
  const raw = new Uint8Array(await subtle.sign({ name: "ECDSA", hash: SIGNATURE[kind].hash }, privateKey, data));
  return ecdsaDER(raw);
}

/// A Name. `serialNumber` gives the attribute Google's factory root carries.
export function name({ cn, serialNumber }) {
  const attributes = [];
  if (serialNumber) attributes.push(der.set(der.seq(der.oid("2.5.4.5"), der.printable(serialNumber))));
  if (cn) attributes.push(der.set(der.seq(der.oid("2.5.4.3"), der.utf8(cn))));
  return der.seq(...attributes);
}

let serialCounter = 0x1000;

/// A v3 certificate. `extensions` is [{ oid, value }] with `value` the DER
/// that goes inside the extnValue OCTET STRING.
export async function certificate({ subject, issuer, publicKey, signer, serial, notBefore = NOW - 86400, notAfter = NOW + 86400, extensions = [] }) {
  const alg = der.seq(der.oid(SIGNATURE[kindOf(signer)].oid));
  const spki = new Uint8Array(await subtle.exportKey("spki", publicKey));
  const serialBytes = serial ? fromHex(serial) : Uint8Array.of((serialCounter >> 8) & 0xff, serialCounter++ & 0xff);
  const tbs = der.seq(
    der.explicit(0, der.int(2)),
    der.int(serialBytes),
    alg,
    issuer,
    der.seq(der.time(notBefore), der.time(notAfter)),
    subject,
    spki,
    ...(extensions.length
      ? [der.explicit(3, der.seq(...extensions.map(({ oid, value }) => der.seq(der.oid(oid), der.octet(value)))))]
      : []),
  );
  return der.seq(tbs, alg, der.bits(await sign(signer, tbs)));
}

/// A self-signed root, with its keys.
export async function root({ kind = "P-384", cn = "Test Root", serialNumber } = {}) {
  const keys = await keyPair(kind);
  const subject = name({ cn, serialNumber });
  const cert = await certificate({ subject, issuer: subject, publicKey: keys.publicKey, signer: keys.privateKey, notBefore: NOW - 86400 * 365, notAfter: NOW + 86400 * 365 * 10 });
  return { keys, subject, cert };
}

/// An intermediate CA under `parent`.
export async function intermediate(parent, { kind = "P-384", cn = "Test Intermediate", serial, notAfter } = {}) {
  const keys = await keyPair(kind);
  const subject = name({ cn });
  const cert = await certificate({ subject, issuer: parent.subject, publicKey: keys.publicKey, signer: parent.keys.privateKey, serial, notAfter });
  return { keys, subject, cert };
}

const rawPublicKey = async (publicKey) => new Uint8Array(await subtle.exportKey("raw", publicKey));
const jwkOf = async (publicKey) => {
  const jwk = await subtle.exportKey("jwk", publicKey);
  return jwk.kty === "EC" ? { kty: "EC", crv: jwk.crv, x: jwk.x, y: jwk.y } : { kty: "RSA", n: jwk.n, e: jwk.e };
};

const basePayload = (claim, subJwk) => ({
  iss: "https://self-issued.me",
  aud: AUD,
  sub: SUB,
  nonce: NONCE,
  sub_jwk: subJwk,
  [ATTESTATION_CLAIM]: claim,
});

// ---------------------------------------------------------------- apple-appattest

const AAGUID = {
  production: concat(encoder.encode("appattest"), new Uint8Array(7)),
  development: encoder.encode("appattestdevelop"),
};

/// A whole apple-appattest claim and the root it chains to. Each option bends
/// one part of it.
export async function appleFixture({
  appId = APP_ID,
  assertionAppId = appId,
  aaguid = "production",
  aud = AUD,
  assertionNonce = NONCE,
  keyId: keyIdOverride,
  tamperAssertion = false,
  assertionCounter = 1,
  leafNotAfter,
} = {}) {
  const ca = await root({ kind: "P-384", cn: "Test App Attestation Root CA" });
  const mid = await intermediate(ca, { kind: "P-384", cn: "Test App Attestation CA 1" });
  const credential = await keyPair("P-256");
  const point = await rawPublicKey(credential.publicKey);
  const keyId = await sha256(point);

  const rpIdHash = await sha256(appId);
  const authData = concat(
    rpIdHash, Uint8Array.of(0x40), new Uint8Array(4), AAGUID[aaguid],
    Uint8Array.of(0, 32), keyId,
    cbor(new Map([[1, 2], [3, -7], [-1, 1], [-2, point.subarray(1, 33)], [-3, point.subarray(33)]])),
  );
  const nonce = await sha256(concat(authData, await appleAttestationClientDataHash(aud, SUB)));
  const leaf = await certificate({
    subject: name({ cn: hexOf(keyId) }),
    issuer: mid.subject,
    publicKey: credential.publicKey,
    signer: mid.keys.privateKey,
    notAfter: leafNotAfter,
    extensions: [{ oid: "1.2.840.113635.100.8.2", value: der.seq(der.explicit(1, der.octet(nonce))) }],
  });
  const attestation = cbor(new Map([
    ["fmt", "apple-appattest"],
    ["attStmt", new Map([["x5c", [leaf, mid.cert]], ["receipt", Uint8Array.of(1, 2, 3)]])],
    ["authData", authData],
  ]));

  const counter = Uint8Array.of(0, 0, 0, assertionCounter);
  const authenticatorData = concat(await sha256(assertionAppId), Uint8Array.of(0x40), counter);
  const signed = await sha256(concat(authenticatorData, await appleAssertionClientDataHash(AUD, SUB, assertionNonce)));
  let signature = ecdsaDER(new Uint8Array(await subtle.sign({ name: "ECDSA", hash: "SHA-256" }, credential.privateKey, signed)));
  if (tamperAssertion) {
    signature = signature.slice();
    signature[signature.length - 1] ^= 0x01;
  }
  const assertion = cbor(new Map([["signature", signature], ["authenticatorData", authenticatorData]]));

  const claim = {
    fmt: "apple-appattest",
    key_id: b64(keyIdOverride ?? keyId),
    attestation: b64url(attestation),
    assertion: b64url(assertion),
  };
  return { payload: basePayload(claim, await jwkOf((await keyPair("P-256")).publicKey)), root: ca.cert };
}

const hexOf = (bytes) => Buffer.from(bytes).toString("hex");

// ---------------------------------------------------------------- android-key

/// KeyDescription (attestation version 300 by default) as the leaf carries it.
export function keyDescription({
  version = 300,
  securityLevel = 1,
  challenge,
  bootState = 0,
  deviceLocked = true,
  packageName = PACKAGE,
  signingCert = SIGNING_CERT,
  rootOfTrustIn = "hardware",
}) {
  const appId = der.seq(
    der.set(der.seq(der.octet(encoder.encode(packageName)), der.int(1))),
    der.set(der.octet(fromHex(signingCert))),
  );
  const rootOfTrust = der.explicit(704, der.seq(
    der.octet(new Uint8Array(32).fill(7)), der.bool(deviceLocked), der.enumerated(bootState), der.octet(new Uint8Array(32).fill(9))));
  const software = der.seq(
    der.explicit(701, der.int(1_700_000_000_000)),
    der.explicit(709, der.octet(appId)),
    ...(rootOfTrustIn === "software" ? [rootOfTrust] : []),
  );
  const hardware = der.seq(
    der.explicit(1, der.set(der.int(2))),
    der.explicit(2, der.int(3)),
    ...(rootOfTrustIn === "hardware" ? [rootOfTrust] : []),
    der.explicit(705, der.int(140000)),
  );
  return der.seq(
    der.int(version), der.enumerated(securityLevel),
    der.int(version), der.enumerated(securityLevel),
    der.octet(challenge), der.octet(new Uint8Array(0)),
    software, hardware,
  );
}

/// A whole android-key claim and the root it chains to.
export async function androidFixture({
  rootKind = "RSA",
  leafKind = "P-256",
  factoryRoot = false,
  aud = AUD,
  description = {},
  intermediateSerial = "0abc1234",
  intermediateNotAfter,
  extensionInIntermediate = false,
  rkp = false,
  otherSubJwk = true,
  tokenSubject = false,
  leafNotAfter = Date.UTC(2048, 0, 1) / 1000,
} = {}) {
  const ca = await root({ kind: rootKind, cn: factoryRoot ? undefined : "Test Key Attestation Root", serialNumber: factoryRoot ? "f92009e853b6b045" : undefined });
  const identityKeys = await keyPair(leafKind);
  const identityJwk = await jwkOf(identityKeys.publicKey);
  const sub = tokenSubject ? await (await import("../../../rp/public/siop-verify.js")).jwkThumbprint(identityJwk) : SUB;
  const challenge = await androidAttestationChallenge(aud, sub, NONCE);
  const extension = { oid: "1.3.6.1.4.1.11129.2.1.17", value: keyDescription({ challenge, ...description }) };
  const midKeys = await keyPair("P-256");
  const midSubject = name({ cn: "Test StrongBox Intermediate" });
  const mid = {
    keys: midKeys,
    subject: midSubject,
    cert: await certificate({
      subject: midSubject, issuer: ca.subject, publicKey: midKeys.publicKey, signer: ca.keys.privateKey,
      serial: intermediateSerial, notAfter: intermediateNotAfter,
      extensions: [
        ...(extensionInIntermediate ? [extension] : []),
        ...(rkp ? [{ oid: "1.3.6.1.4.1.11129.2.1.30", value: cbor(new Map([[1, 3], [4, "TEE"]])) }] : []),
      ],
    }),
  };
  const leafKeys = await keyPair(leafKind);
  const leaf = await certificate({
    subject: name({ cn: "Android Keystore Key" }), issuer: mid.subject,
    publicKey: leafKeys.publicKey, signer: mid.keys.privateKey,
    // What Keystore writes by default: no CA vouches for these.
    notBefore: 0, notAfter: leafNotAfter,
    extensions: [extension],
  });
  const claim = { fmt: "android-key", x5c: [leaf, mid.cert, ca.cert].map(b64) };
  const subJwk = otherSubJwk ? identityJwk : await jwkOf(leafKeys.publicKey);
  return { payload: { ...basePayload(claim, subJwk), sub }, root: ca.cert, intermediateSerial, identityKeys };
}

/// An ES256 Self-Issued ID Token over `payload`, signed with `privateKey`;
/// `sub` becomes the thumbprint of `sub_jwk`.
export async function signIDToken(payload, privateKey, thumbprint) {
  const body = { ...payload, sub: await thumbprint(payload.sub_jwk), iat: NOW, exp: NOW + 600 };
  const part = (value) => b64url(encoder.encode(JSON.stringify(value)));
  const input = `${part({ alg: "ES256", typ: "JWT" })}.${part(body)}`;
  const signature = new Uint8Array(await subtle.sign({ name: "ECDSA", hash: "SHA-256" }, privateKey, encoder.encode(input)));
  return `${input}.${b64url(signature)}`;
}
