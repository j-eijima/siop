// Builds a Self-Issued OP authentication request (OpenID Connect Core 1.0 Section 7.3).
// Every parameter is editable so that non-conforming requests can be sent on
// purpose to see how the OP responds.

import { known, onLanguageChange, t } from "./i18n.js";
import { renderParams } from "./params-table.js";
import { writePendingRequest } from "./pending.js";
import { httpRedirectForbidden, requestedSigningAlg, withSigningAlg } from "./spec-rules.js";

const STORAGE_KEY = "siop-rp.pending-request";

const redirectURI = new URL("callback.html", location.href).toString();

function randomToken() {
  const bytes = crypto.getRandomValues(new Uint8Array(16));
  return Array.from(bytes, (byte) => byte.toString(16).padStart(2, "0")).join("");
}

/// The parameters a Self-Issued OP request is made of. `name` doubles as the
/// query parameter name and as the key for why it is there; `checked` marks
/// the ones the response will be compared against.
function defaultParameters() {
  return [
    { name: "response_type", value: "id_token", ref: "7.1 / 3.2" },
    { name: "client_id", value: redirectURI, ref: "7.2", checked: true },
    { name: "redirect_uri", value: redirectURI, ref: "3.1.2.1" },
    { name: "scope", value: "openid", ref: "3.1.2.1 / 7.1" },
    { name: "nonce", value: randomToken(), ref: "3.2.2.1", checked: true },
    { name: "state", value: randomToken(), ref: "3.1.2.1", checked: true },
  ];
}

/// Optional parameters worth trying against a Self-Issued OP.
const ADDITIONAL = {
  claims: { ref: "5.5" },
  registration: { ref: "7.2.1" },
  id_token_hint: { ref: "3.1.2.1" },
  request: { ref: "6.1" },
  prompt: { ref: "3.1.2.1" },
  max_age: { ref: "3.1.2.1" },
};

let parameters = defaultParameters();

const paramsBox = document.getElementById("params");
const expectationsBox = document.getElementById("expectations");
const requestURLBlock = document.getElementById("requestURL");
const startLink = document.getElementById("start-authentication");
const warningsBox = document.getElementById("warnings");
const warningList = document.getElementById("warningList");
const algSelect = document.getElementById("alg");

function buildRequestURL() {
  const query = new URLSearchParams();
  for (const { name, value } of parameters) {
    if (name && value !== "") query.append(name, value);
  }
  // Section 7.1: the authorization endpoint of a Self-Issued OP is `openid:`.
  return `openid://?${query}`;
}

function valueOf(name) {
  return parameters.find((parameter) => parameter.name === name)?.value ?? "";
}

/// Deviations are reported, not blocked — sending them is the point.
function warnings() {
  const found = [];
  const responseType = valueOf("response_type");
  if (responseType !== "id_token") {
    found.push(t("warn.responseType", { value: responseType || t("note.none") }));
  }
  if (!valueOf("scope").split(" ").includes("openid")) found.push(t("warn.scope"));
  if (!valueOf("nonce")) found.push(t("warn.nonce"));
  const clientID = valueOf("client_id");
  const redirect = valueOf("redirect_uri");
  if (redirect && clientID !== redirect) found.push(t("warn.mismatch", { clientID }));
  // Where the response will actually land: a Self-Issued OP answers to
  // client_id when redirect_uri is left out (7.2). This RP is a web page, so
  // the native-app exception never applies — not even to its own
  // http://localhost default, which is reported like any other
  // (docs/decisions/0013).
  if (httpRedirectForbidden(redirect || clientID)) found.push(t("warn.http"));
  if (clientID && clientID !== redirectURI) found.push(t("warn.elsewhere"));
  const signing = requestedSigningAlg(valueOf("registration"));
  if (signing.invalid) found.push(t("warn.registration"));
  else if (!["RS256", "ES256"].includes(signing.alg)) found.push(t("warn.alg", { alg: signing.alg }));
  return found;
}

const whyFor = (name) => (known(`why.${name}`) ? t(`why.${name}`) : undefined);

/// Rebuilds the fields. Kept separate from `refresh` so that typing in a field
/// never tears down the input that has focus.
function renderFields() {
  renderParams(paramsBox, parameters.map((parameter, index) => ({
    ...parameter,
    why: whyFor(parameter.name),
    // registration is checked too: it names the algorithm the token must be
    // signed with.
    checked: (parameter.checked || parameter.name === "registration") ? t("badge.checked") : undefined,
    // Only added parameters get an editable name; the required ones are fixed.
    onNameChange: parameter.removable
      ? (next) => { parameters[index].name = next; refresh(); }
      : undefined,
    onValueChange: (next) => { parameters[index].value = next; refresh(); },
    onRemove: parameter.removable
      ? () => { parameters.splice(index, 1); render(); }
      : undefined,
  })));
}

/// The request is offered only once its record is written: a response to a
/// request this browser has no record of could never be accepted.
/// `writeFailed` is set when writing it did not succeed, and is reported.
let revision = 0;
let lastRecord = null;
let lastValues = null;
let writable = false;
let writeFailed = false;
startLink.addEventListener("click", (event) => {
  if (!writable) event.preventDefault();
});

function renderWarnings() {
  const found = warnings();
  if (writeFailed) found.push(t("warn.unrecorded"));
  warningsBox.hidden = found.length === 0;
  warningList.replaceChildren(...found.map((warning) => {
    const item = document.createElement("li");
    item.textContent = warning;
    return item;
  }));
}

/// Redraws what depends on the values. `record` is false for a redraw that
/// changes no value — a switch of language — since writing the record then
/// could bring back a request whose response has already been accepted; for
/// the same reason a redraw whose values are unchanged writes nothing.
/// `removed` is the record another tab removed, when that prompted the redraw:
/// the next one is written only if nothing has replaced it since.
function refresh({ record = true, removed = null } = {}) {
  const requestURL = buildRequestURL();
  requestURLBlock.textContent = requestURL.replace(/&/g, "\n&");
  if (writable) startLink.href = requestURL;

  // What the callback will check the response against. The algorithm is the
  // one this request registers, so the response is held to what was asked for
  // and never to what it says of itself (docs/decisions/0017).
  const signing = requestedSigningAlg(valueOf("registration"));
  algSelect.value = signing.alg;
  const expected = {
    nonce: valueOf("nonce"),
    state: valueOf("state"),
    audience: valueOf("client_id"),
    alg: signing.alg,
    requestURL,
  };
  const serialized = JSON.stringify(expected);
  if (record && serialized !== lastValues) {
    lastValues = serialized;
    const run = ++revision;
    writable = false;
    writeFailed = false;
    startLink.removeAttribute("href");
    // Under the lock the result page claims with, so a write never lands
    // between a claim's check and its removal, and an edit overtaken by a
    // newer one while it waited writes nothing.
    writePendingRequest({ setItem: (key, value) => localStorage.setItem(key, value) },
      STORAGE_KEY, navigator.locks, expected,
      () => run === revision && (removed === null ||
        (lastRecord === removed && localStorage.getItem(STORAGE_KEY) === null)))
      .then((written) => {
        if (run !== revision) return;
        writable = written;
        writeFailed = !written;
        if (written) {
          lastRecord = serialized;
          startLink.href = requestURL;
        }
        renderWarnings();
      });
  }
  renderWarnings();
  renderParams(expectationsBox, [
    { name: "aud", value: expected.audience, why: t("expect.aud") },
    { name: "nonce", value: expected.nonce, why: t("expect.nonce") },
    { name: "state", value: expected.state, why: t("expect.state") },
    { name: "alg", value: expected.alg, why: t(`expect.alg.${signing.source}`) },
  ]);

  // Section 7.3 request, spelled out for anyone reading along in the console.
  console.info("[SIOP RP] authentication request", Object.fromEntries(
    parameters.filter((p) => p.name && p.value !== "").map((p) => [p.name, p.value]),
  ));
}

function render() {
  renderFields();
  refresh();
}

document.getElementById("regenerate").addEventListener("click", () => {
  for (const parameter of parameters) {
    if (parameter.name === "nonce" || parameter.name === "state") parameter.value = randomToken();
  }
  render();
});

document.getElementById("reset").addEventListener("click", () => {
  parameters = defaultParameters();
  render();
});

// The algorithm is asked for in registration (Section 7.2.1), so choosing one
// edits that parameter, keeping whatever else it carries; typing into it
// directly works as well, and the choice follows it.
algSelect.addEventListener("change", () => {
  const index = parameters.findIndex((parameter) => parameter.name === "registration");
  const next = withSigningAlg(index < 0 ? "" : parameters[index].value, algSelect.value);
  if (index < 0) {
    if (next) parameters.push({ name: "registration", value: next, removable: true, ...ADDITIONAL.registration });
  } else if (next) {
    parameters[index].value = next;
  } else {
    parameters.splice(index, 1);
  }
  render();
});

document.getElementById("addParam").addEventListener("click", () => {
  const unused = Object.keys(ADDITIONAL).find((name) => !parameters.some((p) => p.name === name));
  const name = unused ?? "";
  parameters.push({ name, value: "", removable: true, ...(ADDITIONAL[name] ?? {}) });
  render();
});

document.getElementById("copy").addEventListener("click", async (event) => {
  const button = event.currentTarget;
  try {
    await navigator.clipboard.writeText(buildRequestURL());
    button.textContent = t("button.copied");
  } catch {
    button.textContent = t("button.copyFailed");
  }
  setTimeout(() => { button.textContent = t("button.copyURL"); }, 1500);
});

// When the result page in another tab accepts a response, it removes the
// record. Prepare the next request with a fresh nonce and state, so this page
// never offers one that has already been used.
window.addEventListener("storage", (event) => {
  if (event.storageArea !== localStorage || event.key !== STORAGE_KEY ||
      event.newValue !== null || event.oldValue !== lastRecord || !writable) return;
  for (const parameter of parameters) {
    if (parameter.name === "nonce" || parameter.name === "state") parameter.value = randomToken();
  }
  renderFields();
  refresh({ removed: event.oldValue });
});

onLanguageChange(() => {
  renderFields();
  refresh({ record: false });
});
render();
