# Applied の実装例

[English](README.md) | **日本語**

Pure の実装例の上に、OS 固有の保証を足した実装例。どの OpenID 仕様にも含まれず、適合の判定は
これに依存しない([0016](../docs/decisions/0016-pure-and-applied-examples.md))。

## Core 7章との違い

| | Core 7章 | Pure の実装例 | Attested SIOP |
|---|---|---|---|
| リクエスト | `openid:` へ | 同じ | 同じ |
| 署名方式 | 既定は RS256、ES256 も可 | リクエストの `registration` が求めたときだけ ES256([0017](../docs/decisions/0017-es256-on-request.md)) | 同じ |
| ID Token | 7.4 節のクレーム | 同じ | 下のアテステーションのクレームが 1 つ増える |
| RP の検証 | 7.5 節 | 同じ | 7.5 節のあとに、アプリ・識別子・応答・端末 |
| RP が持つもの | 無し | 無し | 受け入れる SIOP アプリの一覧と、Google の失効リスト |
| 追加のクレームを無視する RP | — | — | 純粋な Self-Issued ID Token として検証できる |

Pure の実装例が 7章の範囲内で決めていること: `redirect_uri` は `client_id` と同じでなければならない。
Request Object は扱わず、メタデータでもそう示す([0005](../docs/decisions/0005-no-request-object.md))。
識別子は 1 つの RP のための鍵([0011](../docs/decisions/0011-identities-per-rp.md))。テスト RP は
ブラウザの中で検証する([0006](../docs/decisions/0006-rp-verifies-in-the-browser.md))。SIOPv2 や
OpenID4VP との比較は[トップの README](../README.ja.md#siopv2openid4vp-との関係) にある。

## 各部分の置き場所

| ディレクトリ | 中身 |
|---|---|
| [ios/](ios/) | App Clip としての RP、App Attest を付ける SIOP アプリ、端末で何が使えるかを試す試験アプリ |
| [android/](android/) | Key Attestation を付ける SIOP アプリ。Pure のアプリのソースから作る |
| [rp/](rp/) | 2 種類のアテステーションを検証する RP 側の検証器 |

認証の流れは [ios/auth-sequence.png](ios/auth-sequence.png) に図にしてある。

## どこで何を確かめたか

実装例の価値は、実際に動かした範囲までしか無い。現状は次のとおり。

| 部分 | シミュレータ・エミュレータ | 実機 |
|---|---|---|
| iOS の Attested SIOP(App Attest) | ユニットテスト。App Attest 自体はシミュレータに無い | **確認済み**。iPad Pro 11 インチ、iOS 26.7.3 で、本物の attestation と assertion が検証器のすべての項目を通った([フィクスチャ](rp/test/fixtures/apple-appattest-device.json)) |
| Android の Attested SIOP(Key Attestation) | **確認済み**。API 36 のエミュレータ。チェーンは想定どおり Google のテスト用ルートで終わる | 未確認。Google のアテステーションのルートまでつながるチェーンはまだ取っていない |
| App Clip としての RP | ビルドのみ | 未確認。応答が届くか、fragment が残るか |
| 検証器 | 全項目。上の 2 つの実物のフィクスチャを含む | — |

実機のフィクスチャにある Apple の証明書の有効期限は 3 日だった。iOS アプリは保存した attestation の期限の
1 日前に App Attest の鍵を作り直すので、毎日使う識別子はおよそ 2 日ごとに証明し直すことになる。Apple は
attestation の回数を絞ることがあるので、利用者が増えたときはこの頻度に注意が要る。

## Attested SIOP: 応答したアプリのアテステーション

`openid:` は、登録したどのアプリでも開ける。リクエストの行き先を OS に保証させる代わりに、
SIOP アプリが応答の中で自分が何のアプリかを証明し、RP は受け入れないアプリからの応答を弾く
([0018](../docs/decisions/0018-request-leg-covered-by-attestation.md))。それ以外の点で ID Token は
純粋な Self-Issued ID Token であり、下のクレームを無視する RP はそのまま検証できる。

### クレーム

ID Token に 1 つだけクレームを足し、一緒に署名する。

```
"https://github.com/j-eijima/siop/claims/attestation": { "fmt": "…", … }
```

名前を URI にしているのは、登録済みのクレームと衝突させないため(RFC 7519 4.2 節)。

#### `fmt: "apple-appattest"`(iOS)

App Attest はトークンに署名する Secure Enclave の鍵を証明できないので、識別子ごとに(つまり RP ごとに、RP 間で共有せずに)専用の鍵を作って
それを証明し、応答ごとに assertion を作る。

| メンバー | 値 |
|---|---|
| `key_id` | App Attest の鍵 ID。`DCAppAttestService` が返す base64 のまま |
| `attestation` | attestation object の base64url。鍵を証明したときのものを保存し、毎回の応答に付ける。RP は状態を持たずに検証できる。証明書が期限切れになる前に、SIOP アプリが新しい App Attest の鍵を作って証明し直す([0019](../docs/decisions/0019-attestation-made-per-response.md)) |
| `assertion` | この応答のために作った assertion の base64url |

client data hash は次のとおり。`H` は SHA-256、`‖` は 32 バイトのダイジェストの連結。

- attestation: `H( H("siop-attestation") ‖ H(aud) ‖ H(sub) )` — 鍵をこの RP でのこの識別子に結び付ける
- assertion: `H( H("siop-assertion") ‖ H(aud) ‖ H(sub) ‖ H(nonce) )` — この応答に結び付ける

`aud`・`sub`・`nonce` は ID Token に入っている UTF-8 の文字列。

#### `fmt: "android-key"`(Android)

SIOP アプリは応答ごとに Android Keystore で使い捨ての鍵を作り、attestation challenge を設定して、
その鍵の証明書チェーンを送ってから鍵を捨てる。識別子の署名鍵は証明しない。一度作ったチェーンは
期限切れになり、署名鍵を作り直すと `sub` が変わってしまうため([0019](../docs/decisions/0019-attestation-made-per-response.md))。

| メンバー | 値 |
|---|---|
| `x5c` | DER 証明書の base64(base64url ではない)の配列。葉が先頭で、`KeyStore.getCertificateChain` が返す順 |

attestation challenge は iOS の assertion の client data と同じハッシュ:
`H( H("siop-assertion") ‖ H(aud) ‖ H(sub) ‖ H(nonce) )`。

### RP が確かめること

どちらの形式でも、まず ID Token が 7.5 節の検証をすべて通る。そのうえで次を確かめる。

| | apple-appattest | android-key |
|---|---|---|
| チェーン | Apple の App Attest ルートまで。応答の時点で有効 | Google のアテステーションのルートまで。応答の時点で有効。どの証明書も Google の失効リストに無い。失効リストは RP が渡す必要があり、無ければ失格 |
| どのアプリか | `rpIdHash` が、受け入れる `TEAMID.bundle.id` の SHA-256 | `attestationApplicationId` が、受け入れるパッケージ名と署名証明書のダイジェストを示す |
| 識別子との結び付き | attestation の client data hash が上のとおり。`key_id` が葉の公開鍵の SHA-256 | challenge が `sub` を含む |
| 応答との結び付き | 証明された鍵による、`authenticatorData ‖ assertion の client data hash` への署名 | challenge が `aud` と `nonce` を含む |
| 端末 | `aaguid` が `appattest`(本番)か `appattestdevelop`(開発。設定したときだけ受け入れる) | `verifiedBootState` が VERIFIED。セキュリティレベルが TEE か StrongBox |

受け入れるアプリの一覧は、RP 自身の設定として持つ。
