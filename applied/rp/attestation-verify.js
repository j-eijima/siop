// RP-side verification of the attestation claim of the applied example
// (applied/README.md, "Attestation of the app that answered";
// docs/decisions/0018). It tells the RP which app answered, and that the
// answer is bound to this identity and this response.
//
// Precondition: the payload handed to `verifyAttestationClaim` is the payload
// of an ID Token that already passed every check of rp/public/siop-verify.js
// (Core Section 7.5). This module trusts its `aud`, `sub`, `nonce` and
// `sub_jwk` and does not look at the token's signature again; for
// android-key that signature is what binds the response, so skipping 7.5
// leaves a hole. `verifyWithAttestation` runs both in order.
//
// Pure ES module: no DOM, no network, no dependencies. It runs in the
// browser and under Node on WebCrypto. Like siop-verify.js it reports every
// check as `{ id, ok, expected, actual }` instead of throwing, and it speaks no
// language: a value from the token is returned as it is, anything else is a
// note for the page to put into words.

export const ATTESTATION_CLAIM = "https://github.com/j-eijima/siop/claims/attestation";

// ---------------------------------------------------------------- bytes

const encoder = new TextEncoder();
const subtle = () => globalThis.crypto.subtle;

function toBytes(value) {
  if (value instanceof Uint8Array) return value;
  if (value instanceof ArrayBuffer) return new Uint8Array(value);
  if (ArrayBuffer.isView(value)) return new Uint8Array(value.buffer, value.byteOffset, value.byteLength);
  return encoder.encode(String(value));
}

export async function sha256(value) {
  return new Uint8Array(await subtle().digest("SHA-256", toBytes(value)));
}

function concat(...parts) {
  const out = new Uint8Array(parts.reduce((sum, part) => sum + part.length, 0));
  let offset = 0;
  for (const part of parts) {
    out.set(part, offset);
    offset += part.length;
  }
  return out;
}

const equal = (a, b) => a.length === b.length && a.every((byte, i) => byte === b[i]);

export const hex = (bytes) => Array.from(bytes, (byte) => byte.toString(16).padStart(2, "0")).join("");

/// Standard base64 or base64url, padded or not. `key_id` is base64 as
/// DCAppAttestService returns it; the other members are base64url; x5c is
/// base64. One decoder accepts all three.
export function base64Decode(value) {
  if (typeof value !== "string") throw new TypeError("not a string");
  const clean = value.replace(/\s+/g, "").replace(/-/g, "+").replace(/_/g, "/").replace(/=+$/, "");
  if (!/^[A-Za-z0-9+/]*$/.test(clean)) throw new TypeError("not base64");
  const binary = atob(clean.padEnd(Math.ceil(clean.length / 4) * 4, "="));
  return Uint8Array.from(binary, (char) => char.charCodeAt(0));
}

/// A PEM string, a DER Uint8Array, or base64 DER.
function derOf(cert) {
  if (cert instanceof Uint8Array || cert instanceof ArrayBuffer || ArrayBuffer.isView(cert)) return toBytes(cert);
  const text = String(cert);
  const body = text.includes("-----BEGIN") ? text.replace(/-----(BEGIN|END) CERTIFICATE-----/g, "") : text;
  return base64Decode(body);
}

// ---------------------------------------------------------------- client data (the contract)

/// H( H("siop-attestation") ‖ H(aud) ‖ H(sub) ) — App Attest attestation.
export async function appleAttestationClientDataHash(aud, sub) {
  return sha256(concat(await sha256("siop-attestation"), await sha256(aud), await sha256(sub)));
}

/// H( H("siop-assertion") ‖ H(aud) ‖ H(sub) ‖ H(nonce) ) — App Attest assertion.
export async function appleAssertionClientDataHash(aud, sub, nonce) {
  return sha256(concat(await sha256("siop-assertion"), await sha256(aud), await sha256(sub), await sha256(nonce)));
}

/// H( H("siop-attestation") ‖ H(aud) ) — Key Attestation challenge. `sub`
/// cannot be in it: the key does not exist when the challenge is set.
export async function androidAttestationChallenge(aud) {
  return sha256(concat(await sha256("siop-attestation"), await sha256(aud)));
}

// ---------------------------------------------------------------- CBOR (RFC 8949, the subset App Attest uses)

export function decodeCBOR(input) {
  const bytes = toBytes(input);
  let offset = 0;
  const need = (n) => {
    if (offset + n > bytes.length) throw new RangeError("cbor: truncated");
  };
  const uint = (info) => {
    if (info < 24) return info;
    const size = { 24: 1, 25: 2, 26: 4, 27: 8 }[info];
    if (!size) throw new RangeError("cbor: indefinite or reserved length");
    need(size);
    let value = 0;
    for (let i = 0; i < size; i++) value = value * 256 + bytes[offset + i];
    offset += size;
    if (!Number.isSafeInteger(value)) throw new RangeError("cbor: integer too large");
    return value;
  };
  const item = (depth) => {
    if (depth > 32) throw new RangeError("cbor: too deep");
    need(1);
    const initial = bytes[offset++];
    const major = initial >> 5;
    const info = initial & 0x1f;
    switch (major) {
      case 0: return uint(info);
      case 1: return -1 - uint(info);
      case 2: case 3: {
        const length = uint(info);
        need(length);
        const slice = bytes.slice(offset, offset + length);
        offset += length;
        return major === 2 ? slice : new TextDecoder("utf-8", { fatal: true }).decode(slice);
      }
      case 4: {
        const length = uint(info);
        return Array.from({ length }, () => item(depth + 1));
      }
      case 5: {
        const length = uint(info);
        const map = new Map();
        for (let i = 0; i < length; i++) {
          const key = item(depth + 1);
          map.set(key, item(depth + 1));
        }
        return map;
      }
      case 6: uint(info); return item(depth + 1); // tag: the content is what matters here
      default:
        if (info === 20) return false;
        if (info === 21) return true;
        if (info === 22) return null;
        if (info === 23) return undefined;
        throw new RangeError("cbor: unsupported simple or float");
    }
  };
  const value = item(0);
  if (offset !== bytes.length) throw new RangeError("cbor: trailing bytes");
  return value;
}

// ---------------------------------------------------------------- DER (X.690, read only)

/// One TLV: class (0 universal, 2 context), constructed, tag number, and the
/// content as a view. `der` is the whole encoding, for byte comparisons.
export function readDER(input, start = 0, end = input.length) {
  const bytes = toBytes(input);
  let offset = start;
  const need = (n) => {
    if (offset + n > end) throw new RangeError("der: truncated");
  };
  need(2);
  const first = bytes[offset++];
  const cls = first >> 6;
  const constructed = (first & 0x20) !== 0;
  let tag = first & 0x1f;
  if (tag === 0x1f) {
    tag = 0;
    for (;;) {
      need(1);
      const byte = bytes[offset++];
      tag = tag * 128 + (byte & 0x7f);
      if (!(byte & 0x80)) break;
      if (tag > 0xffffff) throw new RangeError("der: tag too large");
    }
  }
  need(1);
  let length = bytes[offset++];
  if (length & 0x80) {
    const size = length & 0x7f;
    if (size === 0 || size > 4) throw new RangeError("der: unsupported length");
    need(size);
    length = 0;
    for (let i = 0; i < size; i++) length = length * 256 + bytes[offset++];
  }
  need(length);
  return {
    cls, constructed, tag,
    content: bytes.subarray(offset, offset + length),
    der: bytes.subarray(start, offset + length),
    next: offset + length,
  };
}

/// The TLVs inside a constructed value.
export function childrenDER(node) {
  const out = [];
  let offset = 0;
  while (offset < node.content.length) {
    const child = readDER(node.content, offset);
    out.push(child);
    offset = child.next;
  }
  return out;
}

function expect(node, cls, tag) {
  if (!node || node.cls !== cls || node.tag !== tag) throw new RangeError(`der: expected ${cls}/${tag}`);
  return node;
}
const universal = (node, tag) => expect(node, 0, tag);

export function oidString(content) {
  const parts = [];
  let value = 0;
  for (const byte of content) {
    value = value * 128 + (byte & 0x7f);
    if (!(byte & 0x80)) {
      if (parts.length === 0) {
        const first = value < 80 ? Math.floor(value / 40) : 2;
        parts.push(first, value - first * 40);
      } else parts.push(value);
      value = 0;
    }
  }
  return parts.join(".");
}

/// A DER INTEGER as a non-negative Number (enough for versions and enums);
/// big values go through `integerHex`.
function integerNumber(node) {
  universal(node, node.tag === 10 ? 10 : 2);
  let value = 0;
  for (const byte of node.content) value = value * 256 + byte;
  if (node.content[0] & 0x80) value -= 2 ** (8 * node.content.length);
  return value;
}

/// An X.509 serialNumber the way Google's status list keys it: lowercase
/// hexadecimal with leading zeros stripped.
function integerHex(content) {
  return hex(content).replace(/^0+(?=.)/, "");
}

function parseTime(node) {
  const text = new TextDecoder().decode(node.content);
  const m = node.tag === 23
    ? /^(\d{2})(\d{2})(\d{2})(\d{2})(\d{2})(\d{2})Z$/.exec(text)
    : /^(\d{4})(\d{2})(\d{2})(\d{2})(\d{2})(\d{2})Z$/.exec(text);
  if (!m) throw new RangeError("der: bad time");
  let year = Number(m[1]);
  if (node.tag === 23) year += year < 50 ? 2000 : 1900; // RFC 5280 4.1.2.5.1
  return Date.UTC(year, Number(m[2]) - 1, Number(m[3]), Number(m[4]), Number(m[5]), Number(m[6])) / 1000;
}

// ---------------------------------------------------------------- X.509 (RFC 5280, what is needed here)

const OID = {
  ecPublicKey: "1.2.840.10045.2.1",
  rsaEncryption: "1.2.840.113549.1.1.1",
  P256: "1.2.840.10045.3.1.7",
  P384: "1.3.132.0.34",
  P521: "1.3.132.0.35",
  appleNonce: "1.2.840.113635.100.8.2",
  keyDescription: "1.3.6.1.4.1.11129.2.1.17",
  provisioningInfo: "1.3.6.1.4.1.11129.2.1.30",
};

const SIGNATURE_ALGORITHMS = {
  "1.2.840.10045.4.3.2": { kind: "ECDSA", hash: "SHA-256" },
  "1.2.840.10045.4.3.3": { kind: "ECDSA", hash: "SHA-384" },
  "1.2.840.10045.4.3.4": { kind: "ECDSA", hash: "SHA-512" },
  "1.2.840.113549.1.1.11": { kind: "RSA", hash: "SHA-256" },
  "1.2.840.113549.1.1.12": { kind: "RSA", hash: "SHA-384" },
  "1.2.840.113549.1.1.13": { kind: "RSA", hash: "SHA-512" },
  // FIPS 204 / RFC 9881. Google's PQC root; WebCrypto has it in Node, not yet in browsers.
  "2.16.840.1.101.3.4.3.19": { kind: "ML-DSA-87" },
};

const CURVES = { [OID.P256]: "P-256", [OID.P384]: "P-384", [OID.P521]: "P-521" };
const CURVE_BYTES = { "P-256": 32, "P-384": 48, "P-521": 66 };

export function parseCertificate(input) {
  const der = derOf(input);
  const cert = universal(readDER(der), 16);
  if (cert.next !== der.length) throw new RangeError("der: trailing bytes");
  const [tbs, sigAlg, sigValue] = childrenDER(cert);
  universal(tbs, 16);
  const fields = childrenDER(tbs);
  let i = 0;
  if (fields[i].cls === 2 && fields[i].tag === 0) i++; // version
  const serial = universal(fields[i++], 2);
  i++; // signature (inner)
  const issuer = universal(fields[i++], 16);
  const validity = childrenDER(universal(fields[i++], 16));
  const subject = universal(fields[i++], 16);
  const spki = universal(fields[i++], 16);
  const extensions = new Map();
  for (; i < fields.length; i++) {
    if (fields[i].cls === 2 && fields[i].tag === 3) {
      for (const ext of childrenDER(universal(childrenDER(fields[i])[0], 16))) {
        const parts = childrenDER(ext);
        const id = oidString(universal(parts[0], 6).content);
        extensions.set(id, universal(parts[parts.length - 1], 4).content);
      }
    }
  }
  const [keyAlg, keyBits] = childrenDER(spki);
  const keyAlgParts = childrenDER(universal(keyAlg, 16));
  const keyOID = oidString(universal(keyAlgParts[0], 6).content);
  const curve = keyOID === OID.ecPublicKey ? CURVES[oidString(universal(keyAlgParts[1], 6).content)] : undefined;
  const signatureOID = oidString(universal(childrenDER(universal(sigAlg, 16))[0], 6).content);
  const bits = universal(sigValue, 3).content;
  return {
    der,
    tbs: tbs.der,
    serial: integerHex(serial.content),
    issuer: issuer.der,
    subject: subject.der,
    notBefore: parseTime(validity[0]),
    notAfter: parseTime(validity[1]),
    spki: spki.der,
    keyOID,
    curve,
    /// The subjectPublicKey BIT STRING without its unused-bits byte: for EC
    /// the X9.62 point, 04 ‖ x ‖ y when uncompressed.
    publicKey: universal(keyBits, 3).content.subarray(1),
    signatureOID,
    signature: bits.subarray(1),
    extensions,
  };
}

/// ECDSA in X.509 is DER SEQUENCE { r, s }; WebCrypto wants r ‖ s, each the
/// curve's size.
function ecdsaRaw(der, curve) {
  const size = CURVE_BYTES[curve];
  const [r, s] = childrenDER(universal(readDER(der), 16)).map((n) => universal(n, 2).content);
  const fit = (int) => {
    let v = int;
    while (v.length > size && v[0] === 0) v = v.subarray(1);
    if (v.length > size) throw new RangeError("ecdsa: integer too long");
    const out = new Uint8Array(size);
    out.set(v, size - v.length);
    return out;
  };
  return concat(fit(r), fit(s));
}

async function importPublicKey(cert, use) {
  if (cert.keyOID === OID.ecPublicKey) {
    if (!cert.curve) throw new Error("unsupported curve");
    return subtle().importKey("spki", cert.spki, { name: "ECDSA", namedCurve: cert.curve }, true, ["verify"]);
  }
  if (cert.keyOID === OID.rsaEncryption) {
    return subtle().importKey("spki", cert.spki, { name: "RSASSA-PKCS1-v1_5", hash: use?.hash ?? "SHA-256" }, true, ["verify"]);
  }
  if (cert.keyOID === "2.16.840.1.101.3.4.3.19") {
    return subtle().importKey("spki", cert.spki, { name: "ML-DSA-87" }, true, ["verify"]);
  }
  throw new Error(`unsupported key ${cert.keyOID}`);
}

/// Whether `issuer`'s key made `cert`'s signature (both parsed). Throws when
/// the algorithm cannot be checked here.
export async function verifyCertificateSignature(cert, issuer) {
  const alg = SIGNATURE_ALGORITHMS[cert.signatureOID];
  if (!alg) throw new Error(`unsupported signature ${cert.signatureOID}`);
  const key = await importPublicKey(issuer, alg);
  if (alg.kind === "ECDSA") {
    if (issuer.keyOID !== OID.ecPublicKey) return false;
    return subtle().verify({ name: "ECDSA", hash: alg.hash }, key, ecdsaRaw(cert.signature, issuer.curve), cert.tbs);
  }
  if (alg.kind === "RSA") {
    if (issuer.keyOID !== OID.rsaEncryption) return false;
    return subtle().verify({ name: "RSASSA-PKCS1-v1_5" }, key, cert.signature, cert.tbs);
  }
  return subtle().verify({ name: alg.kind }, key, cert.signature, cert.tbs);
}

/// The leaf key as JWK members, for comparing with `sub_jwk`.
async function publicJWK(cert) {
  const jwk = await subtle().exportKey("jwk", await importPublicKey(cert));
  return jwk.kty === "EC" ? { kty: "EC", crv: jwk.crv, x: jwk.x, y: jwk.y } : { kty: jwk.kty, n: jwk.n, e: jwk.e };
}

// ---------------------------------------------------------------- shared chain checks

const iso = (seconds) => new Date(seconds * 1000).toISOString();

/// chain: each certificate is signed by the next and names it as issuer.
/// root: the top of the chain is one of `roots` (same SubjectPublicKeyInfo,
/// as Google states the test: "contains this public key"), or is signed by one
/// (Apple's x5c leaves the root out).
/// Returns the full path, leaf first, with the anchor last when it was not
/// in the chain.
async function checkChain(certs, roots, record) {
  let chainOK = true;
  let chainActual = { note: "signedInOrder", count: certs.length };
  for (let i = 0; i + 1 < certs.length; i++) {
    let ok = false;
    try {
      ok = equal(certs[i].issuer, certs[i + 1].subject) && await verifyCertificateSignature(certs[i], certs[i + 1]);
      if (!ok) chainActual = { note: "brokenAt", index: i };
    } catch (error) {
      chainActual = { note: "unverifiable", index: i, reason: error.message };
    }
    if (!ok) {
      chainOK = false;
      break;
    }
  }
  record("chain", chainOK, { note: "signedInOrder" }, chainActual);

  const top = certs[certs.length - 1];
  let anchor = roots.find((root) => equal(root.spki, top.spki));
  let path = certs;
  if (!anchor) {
    for (const root of roots) {
      try {
        if (equal(top.issuer, root.subject) && await verifyCertificateSignature(top, root)) {
          anchor = root;
          path = [...certs, root];
          break;
        }
      } catch {
        // an algorithm this runtime cannot check: not this root
      }
    }
  }
  record("root", Boolean(anchor) && chainOK,
    { note: "trustedRoot", count: roots.length },
    anchor ? { note: "root", sha256: hex(await sha256(anchor.der)) } : { note: "untrustedRoot", sha256: hex(await sha256(top.der)) });
  return { path, anchored: Boolean(anchor) && chainOK };
}

function checkValidity(certs, now, record, { skip = [], note } = {}) {
  const expired = certs.findIndex((cert, i) => !skip.includes(i) && !(cert.notBefore <= now && now <= cert.notAfter));
  record("validity", expired < 0,
    { note: "validAt", time: iso(now), ...(note ? { policy: note } : {}) },
    expired < 0 ? { note: "valid", checked: certs.length - skip.length }
      : { note: "outsideValidity", index: expired, notBefore: iso(certs[expired].notBefore), notAfter: iso(certs[expired].notAfter) });
}

function loadRoots(list) {
  return list.map((root) => parseCertificate(root));
}

// ---------------------------------------------------------------- the claim

/// Checks the attestation claim of an ID Token payload that has already
/// passed Section 7.5 (see the precondition at the top).
///
/// options:
///   apple:   { appIds: ["TEAMID.bundle.id"], allowDevelopment: false }
///   android: { apps: [{ packageName, signingCertSha256: [hex] }],
///              revokedSerials: Set or array of lowercase hex serials —
///              the keys of https://android.googleapis.com/attestation/status,
///              fetched by the caller; nothing is fetched here }
///   now:     seconds since the epoch (default: the clock)
///   roots:   { apple: [...], android: [...] } PEM or DER; default the
///            production roots embedded below
export async function verifyAttestationClaim(payload, options = {}) {
  const checks = [];
  const record = (id, ok, expected, actual) => {
    checks.push({ id, ok, expected, actual });
    return ok;
  };
  const done = (fmt) => ({ ok: checks.length > 0 && checks.every((check) => check.ok), fmt, checks });

  const claim = payload?.[ATTESTATION_CLAIM];
  const fmt = claim && typeof claim === "object" ? claim.fmt : undefined;
  const formats = { note: "oneOf", values: ["apple-appattest", "android-key"] };
  if (fmt !== "apple-appattest" && fmt !== "android-key") {
    record("format", false, formats, claim === undefined ? { note: "none" } : { note: "unknownFormat", fmt: String(fmt ?? "") });
    return done(null);
  }
  const aud = Array.isArray(payload.aud) && payload.aud.length === 1 ? payload.aud[0] : payload.aud;
  if (typeof aud !== "string" || typeof payload.sub !== "string") {
    record("format", false, { note: "audAndSub" }, { note: "missingAudOrSub" });
    return done(fmt);
  }
  const now = options.now ?? Date.now() / 1000;
  if (fmt === "apple-appattest") await verifyAppleAppAttest(claim, payload, aud, now, options, record);
  else await verifyAndroidKey(claim, payload, aud, now, options, record);
  return done(fmt);
}

/// Section 7.5 then the claim. Returns both results; the claim is not looked
/// at unless the token passed (null then).
export async function verifyWithAttestation(idToken, siopOptions, attestationOptions) {
  const { verifySelfIssuedIDToken } = await import("../../rp/public/siop-verify.js");
  const selfIssued = await verifySelfIssuedIDToken(idToken, siopOptions);
  const attestation = selfIssued.ok ? await verifyAttestationClaim(selfIssued.payload, attestationOptions) : null;
  return { ok: selfIssued.ok && Boolean(attestation?.ok), selfIssued, attestation };
}

// ---------------------------------------------------------------- apple-appattest

const AAGUID_PRODUCTION = concat(encoder.encode("appattest"), new Uint8Array(7));
const AAGUID_DEVELOPMENT = encoder.encode("appattestdevelop");

/// WebAuthn authenticator data (Level 2, 6.1), as App Attest fills it.
function parseAuthData(bytes, attested) {
  if (bytes.length < 37) throw new RangeError("authData: short");
  const out = {
    rpIdHash: bytes.subarray(0, 32),
    flags: bytes[32],
    counter: ((bytes[33] << 24) >>> 0) + (bytes[34] << 16) + (bytes[35] << 8) + bytes[36],
  };
  if (attested) {
    if (bytes.length < 55) throw new RangeError("authData: no attested credential data");
    out.aaguid = bytes.subarray(37, 53);
    const length = (bytes[53] << 8) + bytes[54];
    if (bytes.length < 55 + length) throw new RangeError("authData: short credentialId");
    out.credentialId = bytes.subarray(55, 55 + length);
  }
  return out;
}

const field = (map, name) => (map instanceof Map ? map.get(name) : undefined);

// Steps follow Apple, "Validating apps that connect to your server"
// (https://developer.apple.com/documentation/devicecheck/validating-apps-that-connect-to-your-server),
// with clientData replaced by the client data hashes of applied/README.md:
// iOS hands App Attest the hash itself (attestKey / generateAssertion take
// `clientDataHash`), so there is no clientData to hash here.
async function verifyAppleAppAttest(claim, payload, aud, now, options, record) {
  const appIds = options.apple?.appIds ?? [];
  const allowDevelopment = options.apple?.allowDevelopment === true;

  let keyId, attestation, authData, certs, assertion, assertionAuth;
  try {
    keyId = base64Decode(claim.key_id);
    const object = decodeCBOR(base64Decode(claim.attestation));
    if (field(object, "fmt") !== "apple-appattest") throw new Error("fmt");
    const x5c = field(field(object, "attStmt"), "x5c");
    attestation = field(object, "authData");
    if (!Array.isArray(x5c) || x5c.length === 0 || !(attestation instanceof Uint8Array)) throw new Error("members");
    certs = x5c.map((der) => parseCertificate(der));
    authData = parseAuthData(attestation, true);
    const decoded = decodeCBOR(base64Decode(claim.assertion));
    assertion = { signature: field(decoded, "signature"), authenticatorData: field(decoded, "authenticatorData") };
    if (!(assertion.signature instanceof Uint8Array) || !(assertion.authenticatorData instanceof Uint8Array)) throw new Error("assertion");
    assertionAuth = parseAuthData(assertion.authenticatorData, false);
  } catch (error) {
    record("format", false, { note: "appAttest" }, { note: "undecodable", reason: error.message });
    return;
  }
  record("format", true, { note: "appAttest" }, { note: "appAttest", certificates: certs.length });

  // Step 1: x5c — credCert then intermediate — chains to Apple's root.
  const roots = loadRoots(options.roots?.apple ?? APPLE_APP_ATTESTATION_ROOTS);
  const { path } = await checkChain(certs, roots, record);
  checkValidity(path, now, record);

  // Steps 2–4: nonce = SHA256(authData ‖ clientDataHash) is in credCert's
  // extension 1.2.840.113635.100.8.2, SEQUENCE { [1] EXPLICIT OCTET STRING }.
  const leaf = certs[0];
  const clientDataHash = await appleAttestationClientDataHash(aud, payload.sub);
  const nonce = await sha256(concat(attestation, clientDataHash));
  let embedded = null;
  try {
    const ext = leaf.extensions.get(OID.appleNonce);
    if (ext) {
      const seq = universal(readDER(ext), 16);
      const tagged = childrenDER(seq)[0];
      const inner = tagged.cls === 2 ? childrenDER(tagged)[0] : tagged;
      embedded = universal(inner, 4).content;
    }
  } catch {
    embedded = null;
  }
  record("identity", embedded !== null && equal(embedded, nonce),
    hex(nonce), embedded ? hex(embedded) : { note: "noNonceExtension" });

  // Step 5 and 9: key_id = SHA256(credCert public key, X9.62 uncompressed)
  // = credentialId. Step 7: counter is 0 in the attestation.
  const keyHash = await sha256(leaf.publicKey);
  const keyOK = leaf.curve === "P-256" && leaf.publicKey[0] === 0x04
    && equal(keyHash, keyId) && equal(authData.credentialId, keyId) && authData.counter === 0;
  record("key", keyOK, hex(keyHash),
    !equal(keyHash, keyId) ? { note: "keyIdMismatch", keyId: hex(keyId) }
      : !equal(authData.credentialId, keyId) ? { note: "credentialIdMismatch", credentialId: hex(authData.credentialId) }
        : authData.counter !== 0 ? { note: "counter", counter: authData.counter }
          : hex(keyId));

  // Step 6: rpIdHash = SHA256(App ID). An App Clip's attestation carries the
  // full app's App ID, so the full app's ID is the one to accept.
  let matched = null;
  for (const appId of appIds) {
    if (equal(await sha256(appId), authData.rpIdHash)) matched = appId;
  }
  record("app", matched !== null, { note: "oneOf", values: appIds }, matched ?? { note: "rpIdHash", hex: hex(authData.rpIdHash) });

  // Step 8: aaguid.
  const production = equal(authData.aaguid, AAGUID_PRODUCTION);
  const development = equal(authData.aaguid, AAGUID_DEVELOPMENT);
  record("device", production || (development && allowDevelopment),
    { note: allowDevelopment ? "productionOrDevelopment" : "production" },
    production ? { note: "production" } : development ? { note: "development" } : { note: "aaguid", hex: hex(authData.aaguid) });

  // Assertion, "Verify the assertion" steps 1–4: nonce =
  // SHA256(authenticatorData ‖ clientDataHash), and `signature` is an ECDSA
  // signature over nonce with the attested key — DER, with SHA-256 applied to
  // nonce as the signed message (the Secure Enclave's
  // ecdsaSignatureMessageX962SHA256), so WebCrypto verifies `nonce` as data.
  // rpIdHash is the accepted App ID's. Step 5 (counter above the previous
  // one) needs state; the RP keeps none (applied/README.md), and the nonce
  // binding replaces it, so only counter > 0 is checked.
  let responseOK = false;
  let responseActual;
  try {
    const assertionHash = await appleAssertionClientDataHash(aud, payload.sub, payload.nonce ?? "");
    const signed = await sha256(concat(assertion.authenticatorData, assertionHash));
    const key = await importPublicKey(leaf);
    const verified = await subtle().verify({ name: "ECDSA", hash: "SHA-256" }, key, ecdsaRaw(assertion.signature, "P-256"), signed);
    const rpOK = equal(assertionAuth.rpIdHash, authData.rpIdHash) && matched !== null;
    responseOK = verified && rpOK && assertionAuth.counter > 0;
    responseActual = !verified ? { note: "invalidSignature" }
      : !rpOK ? { note: "rpIdHash", hex: hex(assertionAuth.rpIdHash) }
        : assertionAuth.counter === 0 ? { note: "counter", counter: 0 }
          : { note: "validSignature", counter: assertionAuth.counter };
  } catch (error) {
    responseActual = { note: "unverifiable", reason: error.message };
  }
  record("response", responseOK, { note: "validSignature" }, responseActual);
}

// ---------------------------------------------------------------- android-key

const SECURITY_LEVEL = { 0: "Software", 1: "TrustedEnvironment", 2: "StrongBox" };
const BOOT_STATE = { 0: "Verified", 1: "SelfSigned", 2: "Unverified", 3: "Failed" };

/// The fields this verifier reads from an AuthorizationList (context tags,
/// each EXPLICIT): rootOfTrust [704] and attestationApplicationId [709].
function authorizationList(node) {
  const out = {};
  for (const entry of childrenDER(universal(node, 16))) {
    if (entry.cls !== 2) continue;
    const inner = childrenDER(entry)[0];
    if (entry.tag === 704) {
      const [bootKey, locked, state] = childrenDER(universal(inner, 16));
      out.rootOfTrust = {
        verifiedBootKey: hex(universal(bootKey, 4).content),
        deviceLocked: universal(locked, 1).content[0] !== 0,
        verifiedBootState: integerNumber(universal(state, 10)),
      };
    } else if (entry.tag === 709) {
      const app = universal(readDER(universal(inner, 4).content), 16);
      const [infos, digests] = childrenDER(app);
      out.attestationApplicationId = {
        packages: childrenDER(universal(infos, 17)).map((info) => {
          const [name, version] = childrenDER(universal(info, 16));
          return { packageName: new TextDecoder().decode(universal(name, 4).content), version: integerNumber(version) };
        }),
        signatureDigests: childrenDER(universal(digests, 17)).map((d) => hex(universal(d, 4).content)),
      };
    }
  }
  return out;
}

/// KeyDescription, attestation versions 1 to 500: the first eight members
/// keep their places in every version
/// (https://source.android.com/docs/security/features/keystore/attestation#schema).
export function parseKeyDescription(bytes) {
  const fields = childrenDER(universal(readDER(bytes), 16));
  return {
    attestationVersion: integerNumber(fields[0]),
    attestationSecurityLevel: integerNumber(universal(fields[1], 10)),
    keyMintSecurityLevel: integerNumber(universal(fields[3], 10)),
    attestationChallenge: universal(fields[4], 4).content,
    softwareEnforced: authorizationList(fields[6]),
    hardwareEnforced: authorizationList(fields[7]),
  };
}

function normalizeSerial(serial) {
  return String(serial).toLowerCase().replace(/^0+(?=.)/, "");
}

// Steps follow Google, "Verify hardware-backed key pairs with key attestation"
// (https://developer.android.com/privacy-and-security/security-key-attestation).
async function verifyAndroidKey(claim, payload, aud, now, options, record) {
  const apps = options.android?.apps ?? [];
  const revoked = new Set(Array.from(options.android?.revokedSerials ?? [], normalizeSerial));

  let certs, description, attestedIndex;
  try {
    if (!Array.isArray(claim.x5c) || claim.x5c.length < 2) throw new Error("x5c");
    certs = claim.x5c.map((cert) => parseCertificate(base64Decode(cert)));
    // "Only the first occurrence of the extension in the chain can be
    // trusted": the one nearest the root. It has to be the leaf, whose key is
    // sub_jwk; one further down was not issued by the secure hardware.
    attestedIndex = -1;
    for (let i = certs.length - 1; i >= 0; i--) {
      if (certs[i].extensions.has(OID.keyDescription)) {
        attestedIndex = i;
        break;
      }
    }
    if (attestedIndex < 0) throw new Error("no KeyDescription");
    description = parseKeyDescription(certs[attestedIndex].extensions.get(OID.keyDescription));
  } catch (error) {
    record("format", false, { note: "keyAttestation" }, { note: "undecodable", reason: error.message });
    return;
  }
  record("format", attestedIndex === 0, { note: "keyAttestation" },
    attestedIndex === 0 ? { note: "keyAttestation", certificates: certs.length, attestationVersion: description.attestationVersion }
      : { note: "extensionNotInLeaf", index: attestedIndex });

  const roots = loadRoots(options.roots?.android ?? GOOGLE_HARDWARE_ATTESTATION_ROOTS);
  const { path } = await checkChain(certs, roots, record);

  // Validity. Google: factory-provisioned keys chaining to the root with
  // subject SERIALNUMBER=f92009e853b6b045 stay trustworthy "regardless of
  // certificate validity period", while Remote Key Provisioning certificates
  // "continue to have their validity period checked". RKP chains carry the
  // provisioning information extension (1.3.6.1.4.1.11129.2.1.30), which is
  // "only present in newer certificate chains", so a chain without it, on
  // that root, is treated as factory and its dates are not checked. The
  // leaf's dates are never checked: the device's keystore writes them from
  // KeyGenParameterSpec (by default 1970 to 2048), and no CA vouches for them.
  const top = path[path.length - 1];
  const factoryRoot = hex(top.subject).includes(hex(encoder.encode("f92009e853b6b045")));
  const rkp = certs.some((cert) => cert.extensions.has(OID.provisioningInfo));
  if (factoryRoot && !rkp) {
    record("validity", true, { note: "validAt", time: iso(now), policy: "factoryNotChecked" }, { note: "factoryNotChecked" });
  } else {
    checkValidity(path, now, record, { skip: [0], note: "leafNotChecked" });
  }

  // Revocation: no certificate's serial on the caller's copy of Google's status list.
  const hit = certs.find((cert) => revoked.has(cert.serial));
  record("revocation", !hit, { note: "notRevoked", listed: revoked.size },
    hit ? { note: "revoked", serial: hit.serial } : { note: "notRevoked" });

  // Which app: attestationApplicationId (tag 709) names an accepted package
  // and signing-certificate digest. Keystore puts it in softwareEnforced.
  const appId = description.softwareEnforced.attestationApplicationId ?? description.hardwareEnforced.attestationApplicationId;
  const accepted = apps.find((app) => appId?.packages.some((p) => p.packageName === app.packageName)
    && (app.signingCertSha256 ?? []).some((digest) => appId.signatureDigests.includes(String(digest).toLowerCase().replace(/[^0-9a-f]/g, ""))));
  record("app", Boolean(accepted),
    { note: "oneOf", values: apps.map((app) => app.packageName) },
    accepted ? accepted.packageName
      : appId ? { note: "app", packages: appId.packages.map((p) => p.packageName), signatureDigests: appId.signatureDigests }
        : { note: "noApplicationId" });

  // Bound to the identity: the challenge set when the key was generated.
  const challenge = await androidAttestationChallenge(aud);
  record("identity", equal(description.attestationChallenge, challenge), hex(challenge), hex(description.attestationChallenge));

  // The attested key is sub_jwk.
  let keyOK = false;
  let keyActual;
  try {
    const leafJWK = await publicJWK(certs[0]);
    const jwk = payload.sub_jwk ?? {};
    const members = leafJWK.kty === "EC" ? ["kty", "crv", "x", "y"] : ["kty", "n", "e"];
    keyOK = members.every((name) => leafJWK[name] === jwk[name]);
    keyActual = keyOK ? { note: "sameKey" } : { note: "otherKey", leaf: leafJWK };
  } catch (error) {
    keyActual = { note: "unverifiable", reason: error.message };
  }
  record("key", keyOK, { note: "subJwk" }, keyActual);

  // Device: attestation in TEE or StrongBox, booted verified and locked. The
  // root of trust is read from hardwareEnforced only; a software list's word
  // on the boot state is not evidence.
  const level = description.attestationSecurityLevel;
  const root = description.hardwareEnforced.rootOfTrust;
  const shown = root ?? description.softwareEnforced.rootOfTrust;
  record("device",
    (level === 1 || level === 2) && root?.verifiedBootState === 0 && root?.deviceLocked === true,
    { note: "device", securityLevel: ["TrustedEnvironment", "StrongBox"], verifiedBootState: "Verified", deviceLocked: true },
    {
      note: "device",
      securityLevel: SECURITY_LEVEL[level] ?? String(level),
      verifiedBootState: shown ? (BOOT_STATE[shown.verifiedBootState] ?? String(shown.verifiedBootState)) : "none",
      deviceLocked: shown ? shown.deviceLocked : null,
      list: root ? "hardwareEnforced" : shown ? "softwareEnforced" : "none",
    });
}

// ---------------------------------------------------------------- production roots
//
// Fetched 2026-12-24. Replace them by passing `roots`; tests do.

export const APPLE_APP_ATTESTATION_ROOTS = [
  // Apple App Attestation Root CA — https://www.apple.com/certificateauthority/Apple_App_Attestation_Root_CA.pem
  // Subject: CN=Apple App Attestation Root CA, O=Apple Inc., ST=California
  // SHA-256: 1cb9823ba28ba6ad2d33a006941de2ae4f513ef1d4e831b9f7e0fa7b6242c932
  // Key: id-ecPublicKey
  `-----BEGIN CERTIFICATE-----
MIICITCCAaegAwIBAgIQC/O+DvHN0uD7jG5yH2IXmDAKBggqhkjOPQQDAzBSMSYw
JAYDVQQDDB1BcHBsZSBBcHAgQXR0ZXN0YXRpb24gUm9vdCBDQTETMBEGA1UECgwK
QXBwbGUgSW5jLjETMBEGA1UECAwKQ2FsaWZvcm5pYTAeFw0yMDAzMTgxODMyNTNa
Fw00NTAzMTUwMDAwMDBaMFIxJjAkBgNVBAMMHUFwcGxlIEFwcCBBdHRlc3RhdGlv
biBSb290IENBMRMwEQYDVQQKDApBcHBsZSBJbmMuMRMwEQYDVQQIDApDYWxpZm9y
bmlhMHYwEAYHKoZIzj0CAQYFK4EEACIDYgAERTHhmLW07ATaFQIEVwTtT4dyctdh
NbJhFs/Ii2FdCgAHGbpphY3+d8qjuDngIN3WVhQUBHAoMeQ/cLiP1sOUtgjqK9au
Yen1mMEvRq9Sk3Jm5X8U62H+xTD3FE9TgS41o0IwQDAPBgNVHRMBAf8EBTADAQH/
MB0GA1UdDgQWBBSskRBTM72+aEH/pwyp5frq5eWKoTAOBgNVHQ8BAf8EBAMCAQYw
CgYIKoZIzj0EAwMDaAAwZQIwQgFGnByvsiVbpTKwSga0kP0e8EeDS4+sQmTvb7vn
53O5+FRXgeLhpJ06ysC5PrOyAjEAp5U4xDgEgllF7En3VcE3iexZZtKeYnpqtijV
oyFraWVIyd/dganmrduC1bmTBGwD
-----END CERTIFICATE-----`,
];

export const GOOGLE_HARDWARE_ATTESTATION_ROOTS = [
  // Google hardware attestation root, current
  // Subject: serialNumber=f92009e853b6b045
  // SHA-256: cedb1cb6dc896ae5ec797348bce9286753c2b38ee71ce0fbe34a9a1248800dfc
  // Key: rsaEncryption
  `-----BEGIN CERTIFICATE-----
MIIFHDCCAwSgAwIBAgIJAPHBcqaZ6vUdMA0GCSqGSIb3DQEBCwUAMBsxGTAXBgNV
BAUTEGY5MjAwOWU4NTNiNmIwNDUwHhcNMjIwMzIwMTgwNzQ4WhcNNDIwMzE1MTgw
NzQ4WjAbMRkwFwYDVQQFExBmOTIwMDllODUzYjZiMDQ1MIICIjANBgkqhkiG9w0B
AQEFAAOCAg8AMIICCgKCAgEAr7bHgiuxpwHsK7Qui8xUFmOr75gvMsd/dTEDDJdS
Sxtf6An7xyqpRR90PL2abxM1dEqlXnf2tqw1Ne4Xwl5jlRfdnJLmN0pTy/4lj4/7
tv0Sk3iiKkypnEUtR6WfMgH0QZfKHM1+di+y9TFRtv6y//0rb+T+W8a9nsNL/ggj
nar86461qO0rOs2cXjp3kOG1FEJ5MVmFmBGtnrKpa73XpXyTqRxB/M0n1n/W9nGq
C4FSYa04T6N5RIZGBN2z2MT5IKGbFlbC8UrW0DxW7AYImQQcHtGl/m00QLVWutHQ
oVJYnFPlXTcHYvASLu+RhhsbDmxMgJJ0mcDpvsC4PjvB+TxywElgS70vE0XmLD+O
JtvsBslHZvPBKCOdT0MS+tgSOIfga+z1Z1g7+DVagf7quvmag8jfPioyKvxnK/Eg
sTUVi2ghzq8wm27ud/mIM7AY2qEORR8Go3TVB4HzWQgpZrt3i5MIlCaY504LzSRi
igHCzAPlHws+W0rB5N+er5/2pJKnfBSDiCiFAVtCLOZ7gLiMm0jhO2B6tUXHI/+M
RPjy02i59lINMRRev56GKtcd9qO/0kUJWdZTdA2XoS82ixPvZtXQpUpuL12ab+9E
aDK8Z4RHJYYfCT3Q5vNAXaiWQ+8PTWm2QgBR/bkwSWc+NpUFgNPN9PvQi8WEg5Um
AGMCAwEAAaNjMGEwHQYDVR0OBBYEFDZh4QB8iAUJUYtEbEf/GkzJ6k8SMB8GA1Ud
IwQYMBaAFDZh4QB8iAUJUYtEbEf/GkzJ6k8SMA8GA1UdEwEB/wQFMAMBAf8wDgYD
VR0PAQH/BAQDAgIEMA0GCSqGSIb3DQEBCwUAA4ICAQB8cMqTllHc8U+qCrOlg3H7
174lmaCsbo/bJ0C17JEgMLb4kvrqsXZs01U3mB/qABg/1t5Pd5AORHARs1hhqGIC
W/nKMav574f9rZN4PC2ZlufGXb7sIdJpGiO9ctRhiLuYuly10JccUZGEHpHSYM2G
tkgYbZba6lsCPYAAP83cyDV+1aOkTf1RCp/lM0PKvmxYN10RYsK631jrleGdcdkx
oSK//mSQbgcWnmAEZrzHoF1/0gso1HZgIn0YLzVhLSA/iXCX4QT2h3J5z3znluKG
1nv8NQdxei2DIIhASWfu804CA96cQKTTlaae2fweqXjdN1/v2nqOhngNyz1361mF
mr4XmaKH/ItTwOe72NI9ZcwS1lVaCvsIkTDCEXdm9rCNPAY10iTunIHFXRh+7KPz
lHGewCq/8TOohBRn0/NNfh7uRslOSZ/xKbN9tMBtw37Z8d2vvnXq/YWdsm1+JLVw
n6yYD/yacNJBlwpddla8eaVMjsF6nBnIgQOf9zKSe06nSTqvgwUHosgOECZJZ1Eu
zbH4yswbt02tKtKEFhx+v+OTge/06V+jGsqTWLsfrOCNLuA8H++z+pUENmpqnnHo
vaI47gC+TNpkgYGkkBT6B/m/U01BuOBBTzhIlMEZq9qkDWuM2cA5kW5V3FJUcfHn
w1IdYIg2Wxg7yHcQZemFQg==
-----END CERTIFICATE-----`,
  // Google hardware attestation root, current
  // Subject: CN=Key Attestation CA1, OU=Android, O=Google LLC, C=US
  // SHA-256: 6d9db4ce6c5c0b293166d08986e05774a8776ceb525d9e4329520de12ba4bcc0
  // Key: id-ecPublicKey
  `-----BEGIN CERTIFICATE-----
MIICIjCCAaigAwIBAgIRAISp0Cl7DrWK5/8OgN52BgUwCgYIKoZIzj0EAwMwUjEc
MBoGA1UEAwwTS2V5IEF0dGVzdGF0aW9uIENBMTEQMA4GA1UECwwHQW5kcm9pZDET
MBEGA1UECgwKR29vZ2xlIExMQzELMAkGA1UEBhMCVVMwHhcNMjUwNzE3MjIzMjE4
WhcNMzUwNzE1MjIzMjE4WjBSMRwwGgYDVQQDDBNLZXkgQXR0ZXN0YXRpb24gQ0Ex
MRAwDgYDVQQLDAdBbmRyb2lkMRMwEQYDVQQKDApHb29nbGUgTExDMQswCQYDVQQG
EwJVUzB2MBAGByqGSM49AgEGBSuBBAAiA2IABCPaI3FO3z5bBQo8cuiEas4HjqCt
G/mLFfRT0MsIssPBEEU5Cfbt6sH5yOAxqEi5QagpU1yX4HwnGb7OtBYpDTB57uH5
Eczm34A5FNijV3s0/f0UPl7zbJcTx6xwqMIRq6NCMEAwDwYDVR0TAQH/BAUwAwEB
/zAOBgNVHQ8BAf8EBAMCAQYwHQYDVR0OBBYEFFIyuyz7RkOb3NaBqQ5lZuA0QepA
MAoGCCqGSM49BAMDA2gAMGUCMETfjPO/HwqReR2CS7p0ZWoD/LHs6hDi422opifH
EUaYLxwGlT9SLdjkVpz0UUOR5wIxAIoGyxGKRHVTpqpGRFiJtQEOOTp/+s1GcxeY
uR2zh/80lQyu9vAFCj6E4AXc+osmRg==
-----END CERTIFICATE-----`,
  // Google hardware attestation root, current (ML-DSA-87, signs chains for PQC keys only)
  // Subject: C=US, O=Google LLC, OU=Android, CN=PQC Key Attestation CA1
  // SHA-256: 186b2e7eeb8d5b6a644fb6cf26d03ffed25c803da1fb7791d798dac390c4ae28
  // Key: ML-DSA-87
  `-----BEGIN CERTIFICATE-----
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
-----END CERTIFICATE-----`,
  // Google hardware attestation root, previously issued
  // Subject: serialNumber=f92009e853b6b045
  // SHA-256: c1984a3ef45c1e2a918551de10603c86f7051b2249c4891cae3230eabd0c97d5
  // Key: rsaEncryption
  `-----BEGIN CERTIFICATE-----
MIIFYDCCA0igAwIBAgIJAOj6GWMU0voYMA0GCSqGSIb3DQEBCwUAMBsxGTAXBgNV
BAUTEGY5MjAwOWU4NTNiNmIwNDUwHhcNMTYwNTI2MTYyODUyWhcNMjYwNTI0MTYy
ODUyWjAbMRkwFwYDVQQFExBmOTIwMDllODUzYjZiMDQ1MIICIjANBgkqhkiG9w0B
AQEFAAOCAg8AMIICCgKCAgEAr7bHgiuxpwHsK7Qui8xUFmOr75gvMsd/dTEDDJdS
Sxtf6An7xyqpRR90PL2abxM1dEqlXnf2tqw1Ne4Xwl5jlRfdnJLmN0pTy/4lj4/7
tv0Sk3iiKkypnEUtR6WfMgH0QZfKHM1+di+y9TFRtv6y//0rb+T+W8a9nsNL/ggj
nar86461qO0rOs2cXjp3kOG1FEJ5MVmFmBGtnrKpa73XpXyTqRxB/M0n1n/W9nGq
C4FSYa04T6N5RIZGBN2z2MT5IKGbFlbC8UrW0DxW7AYImQQcHtGl/m00QLVWutHQ
oVJYnFPlXTcHYvASLu+RhhsbDmxMgJJ0mcDpvsC4PjvB+TxywElgS70vE0XmLD+O
JtvsBslHZvPBKCOdT0MS+tgSOIfga+z1Z1g7+DVagf7quvmag8jfPioyKvxnK/Eg
sTUVi2ghzq8wm27ud/mIM7AY2qEORR8Go3TVB4HzWQgpZrt3i5MIlCaY504LzSRi
igHCzAPlHws+W0rB5N+er5/2pJKnfBSDiCiFAVtCLOZ7gLiMm0jhO2B6tUXHI/+M
RPjy02i59lINMRRev56GKtcd9qO/0kUJWdZTdA2XoS82ixPvZtXQpUpuL12ab+9E
aDK8Z4RHJYYfCT3Q5vNAXaiWQ+8PTWm2QgBR/bkwSWc+NpUFgNPN9PvQi8WEg5Um
AGMCAwEAAaOBpjCBozAdBgNVHQ4EFgQUNmHhAHyIBQlRi0RsR/8aTMnqTxIwHwYD
VR0jBBgwFoAUNmHhAHyIBQlRi0RsR/8aTMnqTxIwDwYDVR0TAQH/BAUwAwEB/zAO
BgNVHQ8BAf8EBAMCAYYwQAYDVR0fBDkwNzA1oDOgMYYvaHR0cHM6Ly9hbmRyb2lk
Lmdvb2dsZWFwaXMuY29tL2F0dGVzdGF0aW9uL2NybC8wDQYJKoZIhvcNAQELBQAD
ggIBACDIw41L3KlXG0aMiS//cqrG+EShHUGo8HNsw30W1kJtjn6UBwRM6jnmiwfB
Pb8VA91chb2vssAtX2zbTvqBJ9+LBPGCdw/E53Rbf86qhxKaiAHOjpvAy5Y3m00m
qC0w/Zwvju1twb4vhLaJ5NkUJYsUS7rmJKHHBnETLi8GFqiEsqTWpG/6ibYCv7rY
DBJDcR9W62BW9jfIoBQcxUCUJouMPH25lLNcDc1ssqvC2v7iUgI9LeoM1sNovqPm
QUiG9rHli1vXxzCyaMTjwftkJLkf6724DFhuKug2jITV0QkXvaJWF4nUaHOTNA4u
JU9WDvZLI1j83A+/xnAJUucIv/zGJ1AMH2boHqF8CY16LpsYgBt6tKxxWH00XcyD
CdW2KlBCeqbQPcsFmWyWugxdcekhYsAWyoSf818NUsZdBWBaR/OukXrNLfkQ79Iy
ZohZbvabO/X+MVT3rriAoKc8oE2Uws6DF+60PV7/WIPjNvXySdqspImSN78mflxD
qwLqRBYkA3I75qppLGG9rp7UCdRjxMl8ZDBld+7yvHVgt1cVzJx9xnyGCC23Uaic
MDSXYrB4I4WHXPGjxhZuCuPBLTdOLU8YRvMYdEvYebWHMpvwGCF6bAx3JBpIeOQ1
wDB5y0USicV3YgYGmi+NZfhA4URSh77Yd6uuJOJENRaNVTzk
-----END CERTIFICATE-----`,
  // Google hardware attestation root, previously issued
  // Subject: serialNumber=f92009e853b6b045
  // SHA-256: 1ef1a04b8ba58ab94589ac498c8982a783f24ea7307e0159a0c3a73b377d87cc
  // Key: rsaEncryption
  `-----BEGIN CERTIFICATE-----
MIIFHDCCAwSgAwIBAgIJANUP8luj8tazMA0GCSqGSIb3DQEBCwUAMBsxGTAXBgNV
BAUTEGY5MjAwOWU4NTNiNmIwNDUwHhcNMTkxMTIyMjAzNzU4WhcNMzQxMTE4MjAz
NzU4WjAbMRkwFwYDVQQFExBmOTIwMDllODUzYjZiMDQ1MIICIjANBgkqhkiG9w0B
AQEFAAOCAg8AMIICCgKCAgEAr7bHgiuxpwHsK7Qui8xUFmOr75gvMsd/dTEDDJdS
Sxtf6An7xyqpRR90PL2abxM1dEqlXnf2tqw1Ne4Xwl5jlRfdnJLmN0pTy/4lj4/7
tv0Sk3iiKkypnEUtR6WfMgH0QZfKHM1+di+y9TFRtv6y//0rb+T+W8a9nsNL/ggj
nar86461qO0rOs2cXjp3kOG1FEJ5MVmFmBGtnrKpa73XpXyTqRxB/M0n1n/W9nGq
C4FSYa04T6N5RIZGBN2z2MT5IKGbFlbC8UrW0DxW7AYImQQcHtGl/m00QLVWutHQ
oVJYnFPlXTcHYvASLu+RhhsbDmxMgJJ0mcDpvsC4PjvB+TxywElgS70vE0XmLD+O
JtvsBslHZvPBKCOdT0MS+tgSOIfga+z1Z1g7+DVagf7quvmag8jfPioyKvxnK/Eg
sTUVi2ghzq8wm27ud/mIM7AY2qEORR8Go3TVB4HzWQgpZrt3i5MIlCaY504LzSRi
igHCzAPlHws+W0rB5N+er5/2pJKnfBSDiCiFAVtCLOZ7gLiMm0jhO2B6tUXHI/+M
RPjy02i59lINMRRev56GKtcd9qO/0kUJWdZTdA2XoS82ixPvZtXQpUpuL12ab+9E
aDK8Z4RHJYYfCT3Q5vNAXaiWQ+8PTWm2QgBR/bkwSWc+NpUFgNPN9PvQi8WEg5Um
AGMCAwEAAaNjMGEwHQYDVR0OBBYEFDZh4QB8iAUJUYtEbEf/GkzJ6k8SMB8GA1Ud
IwQYMBaAFDZh4QB8iAUJUYtEbEf/GkzJ6k8SMA8GA1UdEwEB/wQFMAMBAf8wDgYD
VR0PAQH/BAQDAgIEMA0GCSqGSIb3DQEBCwUAA4ICAQBOMaBc8oumXb2voc7XCWnu
XKhBBK3e2KMGz39t7lA3XXRe2ZLLAkLM5y3J7tURkf5a1SutfdOyXAmeE6SRo83U
h6WszodmMkxK5GM4JGrnt4pBisu5igXEydaW7qq2CdC6DOGjG+mEkN8/TA6p3cno
L/sPyz6evdjLlSeJ8rFBH6xWyIZCbrcpYEJzXaUOEaxxXxgYz5/cTiVKN2M1G2ok
QBUIYSY6bjEL4aUN5cfo7ogP3UvliEo3Eo0YgwuzR2v0KR6C1cZqZJSTnghIC/vA
D32KdNQ+c3N+vl2OTsUVMC1GiWkngNx1OO1+kXW+YTnnTUOtOIswUP/Vqd5SYgAI
mMAfY8U9/iIgkQj6T2W6FsScy94IN9fFhE1UtzmLoBIuUFsVXJMTz+Jucth+IqoW
Fua9v1R93/k98p41pjtFX+H8DslVgfP097vju4KDlqN64xV1grw3ZLl4CiOe/A91
oeLm2UHOq6wn3esB4r2EIQKb6jTVGu5sYCcdWpXr0AUVqcABPdgL+H7qJguBw09o
jm6xNIrw2OocrDKsudk/okr/AwqEyPKw9WnMlQgLIKw1rODG2NvU9oR3GVGdMkUB
ZutL8VuFkERQGt6vQ2OCw0sV47VMkuYbacK/xyZFiRcrPJPb41zgbQj9XAEyLKCH
ex0SdDrx+tWUDqG8At2JHA==
-----END CERTIFICATE-----`,
  // Google hardware attestation root, previously issued
  // Subject: serialNumber=f92009e853b6b045
  // SHA-256: ab6641178a36e179aa0c1cdddf9a16eb45fa20943e2b8cd7c7c05c26cf8b487a
  // Key: rsaEncryption
  `-----BEGIN CERTIFICATE-----
MIIFHDCCAwSgAwIBAgIJAMNrfES5rhgxMA0GCSqGSIb3DQEBCwUAMBsxGTAXBgNV
BAUTEGY5MjAwOWU4NTNiNmIwNDUwHhcNMjExMTE3MjMxMDQyWhcNMzYxMTEzMjMx
MDQyWjAbMRkwFwYDVQQFExBmOTIwMDllODUzYjZiMDQ1MIICIjANBgkqhkiG9w0B
AQEFAAOCAg8AMIICCgKCAgEAr7bHgiuxpwHsK7Qui8xUFmOr75gvMsd/dTEDDJdS
Sxtf6An7xyqpRR90PL2abxM1dEqlXnf2tqw1Ne4Xwl5jlRfdnJLmN0pTy/4lj4/7
tv0Sk3iiKkypnEUtR6WfMgH0QZfKHM1+di+y9TFRtv6y//0rb+T+W8a9nsNL/ggj
nar86461qO0rOs2cXjp3kOG1FEJ5MVmFmBGtnrKpa73XpXyTqRxB/M0n1n/W9nGq
C4FSYa04T6N5RIZGBN2z2MT5IKGbFlbC8UrW0DxW7AYImQQcHtGl/m00QLVWutHQ
oVJYnFPlXTcHYvASLu+RhhsbDmxMgJJ0mcDpvsC4PjvB+TxywElgS70vE0XmLD+O
JtvsBslHZvPBKCOdT0MS+tgSOIfga+z1Z1g7+DVagf7quvmag8jfPioyKvxnK/Eg
sTUVi2ghzq8wm27ud/mIM7AY2qEORR8Go3TVB4HzWQgpZrt3i5MIlCaY504LzSRi
igHCzAPlHws+W0rB5N+er5/2pJKnfBSDiCiFAVtCLOZ7gLiMm0jhO2B6tUXHI/+M
RPjy02i59lINMRRev56GKtcd9qO/0kUJWdZTdA2XoS82ixPvZtXQpUpuL12ab+9E
aDK8Z4RHJYYfCT3Q5vNAXaiWQ+8PTWm2QgBR/bkwSWc+NpUFgNPN9PvQi8WEg5Um
AGMCAwEAAaNjMGEwHQYDVR0OBBYEFDZh4QB8iAUJUYtEbEf/GkzJ6k8SMB8GA1Ud
IwQYMBaAFDZh4QB8iAUJUYtEbEf/GkzJ6k8SMA8GA1UdEwEB/wQFMAMBAf8wDgYD
VR0PAQH/BAQDAgIEMA0GCSqGSIb3DQEBCwUAA4ICAQBTNNZe5cuf8oiq+jV0itTG
zWVhSTjOBEk2FQvh11J3o3lna0o7rd8RFHnN00q4hi6TapFhh4qaw/iG6Xg+xOan
63niLWIC5GOPFgPeYXM9+nBb3zZzC8ABypYuCusWCmt6Tn3+Pjbz3MTVhRGXuT/T
QH4KGFY4PhvzAyXwdjTOCXID+aHud4RLcSySr0Fq/L+R8TWalvM1wJJPhyRjqRCJ
erGtfBagiALzvhnmY7U1qFcS0NCnKjoO7oFedKdWlZz0YAfu3aGCJd4KHT0MsGiL
Zez9WP81xYSrKMNEsDK+zK5fVzw6jA7cxmpXcARTnmAuGUeI7VVDhDzKeVOctf3a
0qQLwC+d0+xrETZ4r2fRGNw2YEs2W8Qj6oDcfPvq9JySe7pJ6wcHnl5EZ0lwc4xH
7Y4Dx9RA1JlfooLMw3tOdJZH0enxPXaydfAD3YifeZpFaUzicHeLzVJLt9dvGB0b
HQLE4+EqKFgOZv2EoP686DQqbVS1u+9k0p2xbMA105TBIk7npraa8VM0fnrRKi7w
lZKwdH+aNAyhbXRW9xsnODJ+g8eF452zvbiKKngEKirK5LGieoXBX7tZ9D1GNBH2
Ob3bKOwwIWdEFle/YF/h6zWgdeoaNGDqVBrLr2+0DtWoiB1aDEjLWl9FmyIUyUm7
mD/vFDkzF+wm7cyWpQpCVQ==
-----END CERTIFICATE-----`,
];
