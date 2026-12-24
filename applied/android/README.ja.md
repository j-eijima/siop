# Applied の実装例 — Android

[English](README.md) | **日本語**

Pure の Android アプリ([android/](../../android/README.ja.md))に
[応答したアプリのアテステーション](../README.ja.md)を Key Attestation で足したもの。識別子の
署名鍵は、作るときに Android Keystore がアテストし、すべての ID Token がその鍵の証明書チェーンを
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
受け取り、そうでなければ自前のものを使う。`AppliedApplication` が渡すのは:

- **鍵** — pure のアプリと同じ作り方の `AndroidKeystoreIdentityKeys`(ES256 は端末に StrongBox が
  あればその中、RS256 は通常のキーストア)。鍵を作る RP について `setAttestationChallenge` に
  `H( H("siop-attestation") ‖ H(aud) )` を設定する。そのために siopkit は
  `SiopIdentityKeys.createKey` に `client_id` を渡す
- **応答に足すクレーム** — `ResponseClaims` が
  `{"https://github.com/j-eijima/siop/claims/attestation": {"fmt": "android-key", "x5c": [...]}}`
  を返す。`KeyStore.getCertificateChain` のチェーンを base64 で、葉から順に並べる。署名の前に
  集めるので、ほかのクレームと一緒に署名される。トークン自身が設定するクレームを置き換える
  追加クレームは siopkit が拒む

チェーンを読めない応答は送らない。チェーンは鍵と一緒に一度だけ作られ、応答ごとに作るものはない。

## テスト

- `KeyAttestationTest`(`app/src/test/`)— `aud = "https://rp.example.com/clip/callback"` の
  チャレンジが、ほかの実装も固定しているベクタ
  `25471e402eed664f2a63bff272d4e449ae3ec0b3618b75cc9ab7da78904935bf` になること。クレームの形と、
  base64(base64url ではない)であること
- `AttestedIdentityTest`(`app/src/androidTest/`)— pure のアプリのセッションを通して、ES256 と
  RS256 の識別子がリクエストに応答する。トークンが siopkit の検証を通り、葉の公開鍵が `sub_jwk` で、
  チェーンがルートまで検証でき、アテステーション拡張(OID 1.3.6.1.4.1.11129.2.1.17)が `aud` の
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

ログにもタグ `SiopFixture` で分割して書き出す。

エミュレータのチェーンは Google のアテステーションルートではなく Google のテスト用ルートに
行き着き、セキュリティレベルは Software、ブート状態は未検証。[applied/README.ja.md](../README.ja.md)
のとおりに検査する RP は、エミュレータを受け入れる設定にしない限りこれを弾く。エミュレータの
証明書は有効期間が短いので、検証器はトークンの `iat` の時点でチェーンを検査する。

## まだ無いもの

- 実機での実行。チェーンが Google のアテステーションルートに行き着くもの
- リリース用の署名鍵。RP が受け入れるアプリケーション ID は署名証明書を含み、これは Android の
  デバッグ鍵で署名している
