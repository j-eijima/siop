# Applied の実装例 — iOS

[English](README.md) | **日本語**

[Applied の実装例](../README.ja.md)の iOS 側。App Clip として動く RP と、応答ごとに自分が何のアプリかを
証明する SIOP アプリ。Xcode プロジェクトは XcodeGen で `project.yml` から生成する。

## ターゲット

| ターゲット | Bundle ID | 何か |
|---|---|---|
| `SIOPAppliedIdP` | `jp.co.pendako.siop.applied` | `apple-appattest` のアテステーションのクレームを足した SIOPApp |
| `SIOPAppliedRP` | `jp.co.pendako.siop.rp` | App Clip に必要な本体アプリ。自分が何かを示すだけ |
| `SIOPAppliedRPClip` | `jp.co.pendako.siop.rp.Clip` | RP の App Clip。`openid:` にリクエストを送り、応答を検証する |
| `SIOPAppliedIdPProbe` | `jp.co.pendako.siop.probe` | SIOP アプリが自分について RP に示せるものを実機で試す |

流れ全体の概略は `auth-sequence.mmd`(画像は `auth-sequence.png`)。

## アテステーションする SIOP アプリ

`SIOPAppliedIdP` は [SIOPApp](../../ios/README.ja.md) のソースと文字列カタログを、`@main` のある
ファイルを除いてそのままコンパイルする。`AppliedIdP/` にある自前の `@main` がセッションに
`AppAttestClaims` を渡し、これが[取り決め](../README.ja.md#クレーム)のクレームを足す。プロバイダが無ければ
SIOPApp は 7.4 が定める内容だけに署名する。クレームは署名の前に集め、ID Token の中に署名する
([0018](../../docs/decisions/0018-request-leg-covered-by-attestation.md))。

- **識別子ごとに App Attest の鍵を 1 つ。** 識別子が初めて応答するときに鍵を作り
  (`DCAppAttestService.generateKey`)、アテステーションの client data hash でアテストする。鍵 ID と
  アテステーションオブジェクトは Keychain に、識別子の id をキーに識別子ごと 1 件、この端末限りで保存する
- **再利用前**に保存済み CBOR の全 `x5c` 証明書を読む。期限切れ、有効期間前、期限まで1日以下、
  または読み取れない場合は新しい App Attest 鍵を生成・アテストし、保存記録を置き換える。
  識別子の署名鍵と `sub` は変えない(ADR 0019)
- **毎回の応答**に、その鍵 ID とアテステーション、そして `aud`・`sub`・`nonce` を覆うアサーションの
  client data hash に対してその場で作ったアサーションを載せる
- **App Attest が知らなくなった鍵**(アプリを入れ直して Keychain だけが残った場合など)は、
  一度だけ新しい鍵に作り直してアテストし直す
- **識別子を削除する**と、その記録を消す。App Attest に鍵そのものを消す呼び出しは無いが、
  二度と使われない
- **App Attest に対応しない環境**(シミュレータなど)ではクレームを省き、同意画面のプレビューに
  そう表示し、ログにも残す。応答は pure の自己発行 ID Token として送られ、このクレームを求める
  RP には弾かれる。それ以外の App Attest のエラーは応答を止めて表示する

エンタイトルメント `com.apple.developer.devicecheck.appattest-environment` は `development` なので、
`aaguid` は `appattestdevelop` になる。プレビューの 1 行は英語のみで、SIOPApp と共有する文字列カタログには無い。

### SIOPApp と SIOPAppliedIdP はどちらか一方だけ

どちらも `openid:` を登録しており、2 つのアプリが登録したスキームをどちらが開くかを iOS は定めない。
端末にはどちらか一方だけを入れる。

## ビルドとテスト

```
xcodegen generate
xcodebuild -project SIOPApplied.xcodeproj -scheme SIOPAppliedIdP \
  -destination 'platform=iOS Simulator,name=iPhone 17' test
```

他のスキームも同じようにビルドする。`SIOPAppliedIdPTests` は client data hash を全実装が一致させる
テストベクタに固定し、クレームのメンバーを確かめ、保存する鍵の記録を往復させる。合成した証明書と CBOR で期限切れ、1日の境界、中間証明書の
期限切れ、壊れたデータを検査し、実際の App Attest 呼び出しは使わない。App Attest そのものは
実機でしか動かないので、アテステーションとアサーションはどのテストも通らない。
