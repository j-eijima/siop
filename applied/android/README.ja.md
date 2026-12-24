# Applied の実装例 — Android

[English](README.md) | **日本語**

Pure の Android アプリ([android/](../../android/README.ja.md))に
[応答したアプリのアテステーション](../README.ja.md)を Key Attestation で足したもの。応答ごとに
使い捨ての P-256 鍵を Android Keystore でアテストし、ID Token がその鍵の証明書チェーンを
`fmt: "android-key"` のクレームとして運ぶ。画面・記録・プロトコルは pure のアプリのまま。
アプリケーション ID は `jp.co.pendako.siop.applied`。

## ビルド

独自の Gradle ビルドを持ち、pure のコードはその場所のまま使う。pure のビルドには何も影響しない。

| プロジェクト | 中身 |
|---|---|
| `:siopkit` | `android/siopkit` そのもの。ビルドスクリプトもソースもそちらのもの。出力はここの `build/siopkit` に出す |
| `:pure-app` | pure のアプリのソース・リソース・マニフェスト(`android/app/src/main`)を Android ライブラリとしてビルドしたもの |
| `:app` | applied のアプリ。`AppliedApplication`、`KeyAttestation`、独自のアプリ名 |

ここに wrapper は置かない。pure のビルドの wrapper で動かすので、両方が同じ Gradle を使う。
このディレクトリで:

```
../../android/gradlew -p . test                          # チャレンジとクレームを JVM で
../../android/gradlew -p . assembleDebug
../../android/gradlew -p . :app:connectedDebugAndroidTest  # エミュレータか実機が必要
```

pure と applied のどちらのアプリも `openid:` を開く。**同時に入れるのはどちらか一方だけにする**。
両方入っていると、Android がどちらで開くかを尋ねるか、どちらかで開いてしまう。

## 足したもの

pure のアプリは、`Application` が `SiopParts`(`android/app`)を実装していれば 2 つをそこから
受け取り、そうでなければ自前のものを使う。

識別子の鍵は pure の通常の生成処理を使う。pure の拡張ポイントは残してある。
`AppliedApplication` が上書きするのは応答クレームだけ:

- **応答に足すクレーム** — `ResponseClaims` が
  `{"https://github.com/j-eijima/siop/claims/attestation": {"fmt": "android-key", "x5c": [...]}}`
  を返す。`KeyStore.getCertificateChain` のチェーンを base64 で、葉から順に並べる。署名の前に
  集めるので、ほかのクレームと一緒に署名される。トークン自身が設定するクレームを置き換える
  追加クレームは siopkit が拒む

拡張ポイントのシグネチャは
`suspend fun ResponseClaims.claims(request: AuthorizationRequest, identity: SiopIdentity, subject: String): JsonObject`。
セッションが `Dispatchers.IO` で呼ぶため、キーストアの attestation は同意画面の UI を止めない。
取得中は `Phase.Delivering` で処理中の表示になり、取得後は UI コルーチンで承認処理を再開する。
リセットや別のリクエストの受信後は、古い結果や失敗を破棄し、応答を送らない。

応答ごとに EC P-256 鍵を生成し、StrongBox が使えなければ pure の生成処理と同じフォールバックを使う。
チャレンジは `H( H("siop-assertion") ‖ H(aud) ‖ H(sub) ‖ H(nonce) )`(SHA-256、UTF-8)。
チェーン取得後は失敗時も含め使い捨て鍵を削除する。チェーンを読めない応答は送らない。
識別子の署名鍵と `sub` は変わらない(ADR 0019)。

## テスト

- `KeyAttestationTest`(`app/src/test/`)— `aud = "https://rp.example.com/clip/callback"`、
  `sub = "NzbLsXh8uDCcd-6MNwXF4W_7noWXFZAfHkxZsRGC9Xs"`、`nonce = "n-0S6_WzA2Mj"` の
  チャレンジが、ほかの実装も固定しているベクタ
  `b030305b63de2e4549fa186267d18e136c4f9be0f891cc9f9713bd18eaa51b4f` になること。クレームの形と、
  base64(base64url ではない)であること
- `AttestedIdentityTest`(`app/src/androidTest/`)— pure のアプリのセッションを通して、ES256 と
  RS256 の識別子がリクエストに応答する。トークンが siopkit の検証を通り、葉の公開鍵が `sub_jwk` と異なり、
  チェーンがルートまで検証でき、アテステーション拡張(OID 1.3.6.1.4.1.11129.2.1.17)が `aud`・`sub`・`nonce` の
  チャレンジを持ち、そのアプリケーション ID がこのアプリを指すことを確かめる

### RP 用のフィクスチャ

[`applied/rp/test/fixtures/android-key-emulator.json`](../rp/test/fixtures/android-key-emulator.json)
は、このアプリがエミュレータで発行したトークン。RP の検証器を、エミュレータ無しでこれに対して
テストできる。`note` に、作った端末、チェーンが行き着くルート、セキュリティレベルを書いてある。
作り直すには、後でファイルを読めるよう、テスト APK を手で入れて動かす:

```
../../android/gradlew -p . assembleDebug assembleDebugAndroidTest
adb install -r -t app/build/outputs/apk/debug/app-debug.apk
adb install -r -t app/build/outputs/apk/androidTest/debug/app-debug-androidTest.apk
adb shell am instrument -w -e fixture true \
  -e class jp.co.pendako.siop.applied.AttestedIdentityTest#exportsAnIssuedTokenAsAFixture \
  jp.co.pendako.siop.applied.test/androidx.test.runner.AndroidJUnitRunner
adb shell run-as jp.co.pendako.siop.applied cat files/android-key-emulator.json
```

ログにもタグ `SiopFixture` で分割して書き出す。新方式の出力には応答ごとのアテステーションを示す印が付く。
再生成まで旧方式の fixture テストは理由を表示してスキップする。この変更時は sandbox で ADB が使えなかった。

エミュレータのチェーンは Google のアテステーションルートではなく Google のテスト用ルートに
行き着き、セキュリティレベルは Software、ブート状態は未検証。[applied/README.ja.md](../README.ja.md)
のとおりに検査する RP は、エミュレータを受け入れる設定にしない限りこれを弾く。エミュレータの
証明書は有効期間が短いので、検証器はトークンの `iat` の時点でチェーンを検査する。

## まだ無いもの

- 実機での実行。チェーンが Google のアテステーションルートに行き着くもの
- リリース用の署名鍵。RP が受け入れるアプリケーション ID は署名証明書を含み、これは Android の
  デバッグ鍵で署名している
