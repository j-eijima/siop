// The spec's rules on the request itself, which the request page reports as
// departures from the spec.

import assert from "node:assert/strict";
import { describe, it } from "node:test";

import { httpRedirectForbidden, requestedSigningAlg, withSigningAlg } from "../public/spec-rules.js";

const native = { native: true };

describe("redirect_uri のスキーム (3.2.2.1)", () => {
  it("https は通る", () => {
    assert.equal(httpRedirectForbidden("https://rp.example/callback.html"), false);
    assert.equal(httpRedirectForbidden("https://rp.example/callback.html", native), false);
  });

  // The exception belongs to native applications. This RP is a web page,
  // so its own http://localhost default is outside it.
  it("Web のクライアントでは localhost の http も通らない", () => {
    assert.equal(httpRedirectForbidden("http://localhost:8080/callback.html"), true);
    assert.equal(httpRedirectForbidden("http://127.0.0.1:8080/callback.html"), true);
    assert.equal(httpRedirectForbidden("http://[::1]:8080/callback.html"), true);
  });

  it("ネイティブアプリなら localhost とループバックの IPv4 / IPv6 リテラルは例外として通る", () => {
    assert.equal(httpRedirectForbidden("http://localhost:8080/callback", native), false);
    assert.equal(httpRedirectForbidden("http://127.0.0.1:8080/callback", native), false);
    assert.equal(httpRedirectForbidden("http://[::1]:8080/callback", native), false);
  });

  // The exception names three hosts exactly. A loopback address it does not
  // name, or a name that only starts like one, is not in it.
  it("ネイティブアプリでも、仕様が挙げていないホストは例外に入らない", () => {
    assert.equal(httpRedirectForbidden("http://127.0.0.2/callback", native), true);
    assert.equal(httpRedirectForbidden("http://localhost.example/callback", native), true);
    assert.equal(httpRedirectForbidden("http://192.168.1.10:8080/callback", native), true);
  });

  it("http 以外のスキームはこの規則の対象外", () => {
    assert.equal(httpRedirectForbidden("com.example.app://callback"), false);
  });

  it("URL として読めない値はこの規則では判定しない", () => {
    assert.equal(httpRedirectForbidden("not a url"), false);
    assert.equal(httpRedirectForbidden(""), false);
  });
});

// Section 7.2.1 and docs/decisions/0017: the RP asks for ES256 through
// registration, and the response is held to what the request asked for.
describe("署名アルゴリズムの要求 (7.2.1)", () => {
  it("registration が無い・指定しないなら既定の RS256", () => {
    assert.deepEqual(requestedSigningAlg(""), { alg: "RS256", source: "default" });
    assert.deepEqual(requestedSigningAlg(undefined), { alg: "RS256", source: "default" });
    assert.deepEqual(requestedSigningAlg('{"client_name":"RP"}'), { alg: "RS256", source: "default" });
  });

  it("registration の id_token_signed_response_alg をそのまま期待する", () => {
    assert.deepEqual(requestedSigningAlg('{"id_token_signed_response_alg":"ES256"}'),
      { alg: "ES256", source: "registration" });
    assert.deepEqual(requestedSigningAlg('{"id_token_signed_response_alg":"RS256"}'),
      { alg: "RS256", source: "registration" });
    // Not one a Self-Issued OP signs: the page warns, and nothing will pass.
    assert.deepEqual(requestedSigningAlg('{"id_token_signed_response_alg":"PS256"}'),
      { alg: "PS256", source: "registration" });
  });

  it("JSON オブジェクトでない registration や文字列でない指定は不正として既定値で照合する", () => {
    for (const value of ["not json", "[]", "null", '"ES256"', '{"id_token_signed_response_alg":256}']) {
      assert.deepEqual(requestedSigningAlg(value), { alg: "RS256", source: "default", invalid: true }, value);
    }
  });

  it("ES256 を選ぶと registration のほかの中身を残して加える", () => {
    assert.equal(withSigningAlg("", "ES256"), '{"id_token_signed_response_alg":"ES256"}');
    assert.equal(withSigningAlg('{"client_name":"RP"}', "ES256"),
      '{"client_name":"RP","id_token_signed_response_alg":"ES256"}');
    assert.equal(withSigningAlg("not json", "ES256"), '{"id_token_signed_response_alg":"ES256"}');
  });

  it("RS256 は既定値なので、選ぶと指定を外し、空になれば registration ごと外す", () => {
    assert.equal(withSigningAlg('{"id_token_signed_response_alg":"ES256"}', "RS256"), "");
    assert.equal(withSigningAlg('{"client_name":"RP","id_token_signed_response_alg":"ES256"}', "RS256"),
      '{"client_name":"RP"}');
  });
});
