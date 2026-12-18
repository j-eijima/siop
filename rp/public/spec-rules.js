// Rules the spec lays on a request, kept apart from the page so they can be
// tested under Node.

/// The only hosts OpenID Connect Core 3.2.2.1 names, spelled exactly as it
/// names them. Nothing else counts — not 127.0.0.2, not a name that merely
/// begins with "localhost".
const LOOPBACK = new Set(["localhost", "127.0.0.1", "[::1]"]);

/// OpenID Connect Core 3.2.2.1: in the Implicit Flow the redirection URI MUST
/// NOT use the http scheme unless the Client is a native application, which
/// MAY use it with localhost or the loopback literals 127.0.0.1 and [::1].
///
/// The exception belongs to the kind of client, not to the network path: a
/// web page on localhost never leaves the machine either, and is still not
/// covered. Other schemes are not this rule's business, and a value that does
/// not parse as a URL is left to the checks that are.
export function httpRedirectForbidden(uri, { native = false } = {}) {
  let url;
  try {
    url = new URL(uri);
  } catch {
    return false;
  }
  return url.protocol === "http:" && !(native && LOOPBACK.has(url.hostname));
}

/// The default of `id_token_signed_response_alg` (OpenID Connect Dynamic
/// Client Registration 1.0 Section 2), and so of a request that registers none.
export const DEFAULT_SIGNING_ALG = "RS256";

const isObject = (value) => value !== null && typeof value === "object" && !Array.isArray(value);

/// The algorithm a request asks its ID Token to be signed with: the
/// `id_token_signed_response_alg` of its `registration` parameter (Section
/// 7.2.1), or RS256 when it names none. `source` says which of the two it was.
///
/// `invalid` marks a `registration` that is not a JSON object, or that names the
/// algorithm with something other than a string. An OP refuses such a request
/// (docs/decisions/0017); should one answer anyway, it is held to the default.
export function requestedSigningAlg(registration) {
  const fallback = { alg: DEFAULT_SIGNING_ALG, source: "default" };
  if (registration === undefined || registration === null || registration === "") return fallback;
  let metadata;
  try {
    metadata = JSON.parse(registration);
  } catch {
    return { ...fallback, invalid: true };
  }
  if (!isObject(metadata)) return { ...fallback, invalid: true };
  const alg = metadata.id_token_signed_response_alg;
  if (alg === undefined) return fallback;
  if (typeof alg !== "string") return { ...fallback, invalid: true };
  return { alg, source: "registration" };
}

/// `registration` with its `id_token_signed_response_alg` set to `alg`, keeping
/// every other member. RS256 is the default, so asking for it drops the member,
/// and "" is returned when nothing is left — the parameter is then left out. A
/// value that is not a JSON object has nothing to keep, and is replaced.
export function withSigningAlg(registration, alg) {
  let metadata = {};
  try {
    const parsed = JSON.parse(registration);
    if (isObject(parsed)) metadata = parsed;
  } catch { /* not JSON: replaced */ }
  const { id_token_signed_response_alg: _replaced, ...rest } = metadata;
  const next = alg === DEFAULT_SIGNING_ALG ? rest : { ...rest, id_token_signed_response_alg: alg };
  return Object.keys(next).length > 0 ? JSON.stringify(next) : "";
}
