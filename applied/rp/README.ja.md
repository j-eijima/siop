# RP のアテステーション検証器

[English](README.md) | **日本語**

Applied の実装例のアテステーションクレーム([../README.ja.md](../README.ja.md) の「応答したアプリの
アテステーション」)を検証する。どのアプリが応答したか、その応答がこの識別子とこの応答に結び付いて
いるかを確かめる。`attestation-verify.js` はテスト RP の
[siop-verify.js](../../rp/public/siop-verify.js) と同じ作りの純粋な ES モジュールで、DOM もネットワークも
依存パッケージも使わず WebCrypto だけで動く。ブラウザでも Node でも動作する。テスト RP にはまだ
組み込んでいない。

## 使い方

渡す payload は、Section 7.5 の検査をすべて通った ID Token のものでなければならない。このモジュールは
その `aud`・`sub`・`nonce`・`sub_jwk` を信頼し、署名を検証し直さない。署名は識別子の鍵の保持を証明し、
アテステーションのチャレンジは `aud`・`sub`・`nonce` を結び付ける。

```js
import { verifyAttestationClaim, verifyWithAttestation } from "./attestation-verify.js";

const result = await verifyAttestationClaim(payload, {
  apple: { appIds: ["TEAMID.jp.example.siop"], allowDevelopment: false },
  android: {
    apps: [{ packageName: "jp.example.siop", signingCertSha256: ["a1b2…"] }],
    revokedSerials: new Set(Object.keys(status.entries)),
  },
  // now: エポック秒、roots: { apple: [pem], android: [pem] }
});
// { ok, fmt, checks: [{ id, ok, expected, actual }, …] }

// Section 7.5 → クレームの順にまとめて実行する(トークンが落ちたら attestation は null):
await verifyWithAttestation(idToken, { audience, nonce, alg: "ES256" }, options);
```

ネットワークにはアクセスしない。`revokedSerials` には Google の失効リスト
(`https://android.googleapis.com/attestation/status`)のキーを渡す。取得とキャッシュ(`Cache-Control`
に従う)は呼び出し側で行う。照合は Google の書式(先頭の 0 を除いた小文字 16 進)で行う。
`revokedSerials` が無い・undefined・null の場合は `noStatusList` で失敗する。明示的な空配列や
空の Set は取得済みで失効が無いことを表す。`siop-verify.js` と同じく結果は文ではなくノートで返すので、ページ側で言葉にして Section 7.5 の
チェックリストの横に並べられる。

App Clip のアテステーションには本体アプリの App ID が入るので、受け入れリストには本体アプリの ID を書く。

## 何を検査するか

| id | apple-appattest | android-key |
|---|---|---|
| `format` | attestation object が `fmt` `apple-appattest` の CBOR であり、assertion を復号できる | `x5c` を復号でき、ルートに最も近い KeyDescription が葉証明書にある |
| `chain` | 各証明書が次の証明書で署名され、それを発行者として名指ししている | 同じ |
| `root` | Apple の App Attestation ルートで終わる | Google のハードウェアアテステーションルートのどれかで終わる(公開鍵で比較) |
| `validity` | すべての証明書が `now` で有効 | 葉を含むすべての証明書が `now` で有効 |
| `revocation` | —(Apple は失効リストを公開していない) | リストが渡され、`revokedSerials` に載ったシリアルがない |
| `app` | `rpIdHash` = 受け入れる App ID の SHA-256 | `attestationApplicationId` が受け入れるパッケージと署名証明書ダイジェストを名指ししている |
| `identity` | nonce 拡張 = SHA-256(`authData` ‖ attestation のクライアントデータハッシュ) | `attestationChallenge` = `aud`・`sub`・`nonce` から求めた応答ごとの規定値 |
| `key` | `key_id` = `credentialId` = 葉証明書の P-256 点の SHA-256、カウンタは 0 | —(使い捨て鍵) |
| `device` | `aaguid` が `appattest`(許可していれば `appattestdevelop` も可) | セキュリティレベルが TEE か StrongBox、`hardwareEnforced` から読んだ `verifiedBootState` が Verified で `deviceLocked` |
| `response` | assertion をアテストされた鍵で署名しており、その `rpIdHash` が受け入れる App ID で、カウンタが 0 より大きい | `identity` のチャレンジで検査 |

App Attest の手順は Apple の
[Validating apps that connect to your server](https://developer.apple.com/documentation/devicecheck/validating-apps-that-connect-to-your-server)
に従う。assertion の署名は、`nonce` = SHA-256(`authenticatorData` ‖ assertion のクライアントデータハッシュ)
をメッセージとする SHA-256 の ECDSA 署名である。RP は状態を持たないので、カウンタを前回の assertion と
比べることはできない。リプレイはクライアントデータに含まれる nonce で防ぐ。

Key Attestation は Google の
[Verify hardware-backed key pairs with key attestation](https://developer.android.com/privacy-and-security/security-key-attestation)
と、アテステーションバージョン 1〜500 の
[スキーマ](https://source.android.com/docs/security/features/keystore/attestation#schema)に従う。
ADR 0019 に従い、応答ごとに新しい使い捨て鍵をアテストする。
葉・中間・ルートを含む全証明書が応答時点で有効でなければならない。工場出荷時のチェーンや葉の
有効期間検査を省く例外は適用しない。チャレンジは
`H( H("siop-assertion") ‖ H(aud) ‖ H(sub) ‖ H(nonce) )`。葉は `sub_jwk` と一致する必要がない。

本番用のルート証明書は、2026-12-24 に
[Apple](https://www.apple.com/certificateauthority/Apple_App_Attestation_Root_CA.pem) と
[Google の一覧](https://developer.android.com/privacy-and-security/security-key-attestation#root_certificate)
から取得して埋め込んである。RSA、EC P-384、ML-DSA-87 のルートと、以前に発行された RSA ルート証明書 3 枚である。
ブラウザの WebCrypto はまだ ML-DSA に対応していないので、そのルートの下のチェーンは、対応した環境
(Node など)でしか検証できない。このルートが署名するのは耐量子鍵のチェーンだけで、ここで扱う鍵は P-256 か
RSA である。

## テスト

```
node --test
```

パッケージは不要(Node 26 で確認)。どの検査にも、通るケースと落ちるケースがある。どちらも
WebCrypto で作ったテスト用のルート・中間・葉証明書からテストの中で組み立てる。クライアントデータ
ハッシュは、クレーム仕様の共通テストベクタに固定してある。`test/fixtures/android-key-emulator.json`
に応答ごとの方式を示す印があれば、実際のエミュレータのチェーンも検査する。Section 7.5 とパースとチェーンの検証を通り、規定の
応答ごとのチャレンジに一致したうえで、`root` と `device` だけで落ちなければならない。エミュレータの
チェーンは Google のテスト用ルートで終わり、アテステーションは検証されていない・ロックされていない起動の
上のソフトウェアで行われているからである。ファイルが無いか旧方式なら、理由を表示してこのスイートをスキップする。
失効リストの欠落と空リストの違い、`aud`・`sub`・`nonce` の不一致もテストする。
