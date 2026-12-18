# SIOP テスト RP

[English](README.md) | **日本語**

Self-Issued OpenID Provider (OpenID Connect Core 1.0 7章) の動作確認用 Relying Party。

認証リクエストを組み立てて OP に渡し、返ってきた ID Token を Section 7.5 の手順で検証する。
検証は WebCrypto を使ってブラウザ内で完結する — Implicit Flow の応答は URL のフラグメントで
返り、フラグメントはサーバに送信されないため、ID Token がサーバに渡ることはない。

## 起動

```
python3 serve.py            # http://localhost:8080/
python3 serve.py --tls      # https://<この Mac の LAN アドレス>:8443/
python3 serve.py --port 9000
```

静的ファイルを配るだけで、依存パッケージは無い。

検証は WebCrypto で行うが、これは secure context でしか使えない。`http://localhost` は該当するが
LAN アドレスの平文 HTTP は該当しないため、LAN 越しに開いた端末ではページは表示されても検証は
できない。

`--tls` は自己署名証明書で HTTPS を提供する。デスクトップのブラウザなら警告を押し進められるので
これで足りる。**iOS では足りない** — Safari は信頼できない証明書を押し進める手段ごと拒否するため、
ページ自体が開かない。iPhone / iPad で検証まで通すには、証明書を端末に入れて信頼させるか、実際の
証明書を持つ場所に RP を置くかのどちらかになる。ワイルドカード DNS で名前を付けても解決しない —
secure context の判定はスキームであって名前ではない。

## 使い方

1. `http://localhost:8080/` を開く
2. パラメータを必要に応じて編集する(既定値は仕様に沿った最小構成)
3. 「SIOP で識別子を選択 →」で `openid://...` を開く
4. OP が `redirect_uri` のフラグメントに応答を載せて戻ってくると、この RP が送った値と返ってきた
   値が並び、検査ごとの判定が表示される

ページはブラウザの言語に合わせる — 英語か、ブラウザが日本語を優先していれば日本語。ヘッダの
切り替えか、URL の `?lang=en` / `?lang=ja` で変えられ、このブラウザに記憶される。切り替えは
その場で描き直すので、照合済みの結果は失われない。

### リクエストは編集できる

すべてのパラメータを書き換えられ、追加もできる。仕様から外れた値は「仕様との差分」に警告として
出るが、送信は止めない — OP が不正なリクエストをどう扱うかを確かめるのが目的なので、
`response_type=code` や nonce 無しをそのまま送れる。

各パラメータには根拠となる章番号を添えてある。応答と照合するもの — `client_id`・`nonce`・`state`、あれば `registration` —
には印を付け、RP が照合用に控える値としても並べる。応答側も、受け取ったフラグメントの各パラメータを
同じ形式で並べる。別のタブで応答が受け入れられると、リクエスト画面は次のリクエストのために新しい
nonce と state を用意する。結果画面は同じ nonce を二度受け入れない。結果画面が応答を判定するのは
読み込んだときの一度だけで、言語や照合の切り替えは描き直すだけ。規則の全体と、それをブラウザの中で
守る理由は [決定 0015](../docs/decisions/0015-rp-accepts-one-response-per-request.md)(英語)にある。

### 署名アルゴリズムを選ぶ

リクエスト画面では RS256 と ES256 を選べる。ES256 は `registration`(7.2.1)に
`{"id_token_signed_response_alg":"ES256"}` として求め、`registration` にすでにある中身とまとめる。
RS256 は既定値なので、選ぶとその指定を外す。`registration` に直接書いてもよく、選択はそれに合わせて
変わる。アルゴリズムは応答と照合する値と一緒に控え、結果画面はトークンをそれに照らして検証する —
トークン自身が名乗る `alg` には照らさない。OP はアルゴリズムごとに別の識別子で応えるので、切り替えると
`sub` も変わる([決定 0017](../docs/decisions/0017-es256-on-request.md)、英語)。

### 照合の違いを試す

届いたトークンは変えられないが、RP が期待する値は変えられる。検証結果の画面では、同じトークンを
別の `nonce`・`state`・`aud`・署名アルゴリズムで照合し直せるので、ひとつの検査が失敗し、残りは通ったまま表示される
ところを確かめられる。トークン自体には手を付けない。差し替えた期待値での照合は、結果がどうであれ
認証にはならない。

## 検証項目 (Section 7.5)

| 項目 | 内容 |
|---|---|
| JWS 形式 | 3 セグメントに分解でき、ヘッダとペイロードが JSON として読める |
| alg | リクエストが `registration` で登録したアルゴリズム。登録が無ければ `RS256` |
| iss | `https://self-issued.me` |
| sub_jwk | そのアルゴリズムで署名する種類の公開鍵が含まれる: RS256 なら RSA、ES256 なら EC P-256 |
| sub | `sub_jwk` の JWK サムプリント (RFC 7638) と一致する — `e`・`kty`・`n` または `crv`・`kty`・`x`・`y` から |
| 署名 | `sub_jwk` の鍵で検証できる — RSASSA-PKCS1-v1_5、または 64 バイトの `r ‖ s` に対する ECDSA |
| aud | この RP の `client_id` 宛て |
| nonce | リクエストで送った値と一致する |
| state | フラグメントの `state` が送った値と一致する — トークンには含まれないので、トークンとは別に照合する |
| exp | 期限内 |

失敗しても最初の項目で止めず、全項目の結果を一覧で出す。

## テスト

```
node --test
```

Node だけあれば動く。依存パッケージは無い。

- `test/verify.test.mjs` — Swift (`ios/SIOPKit`) と Kotlin (`android/siopkit`) が署名し、
  `test/fixtures/` にコミットした実物の ID Token を検証する。RS256 は `*-issued.json`、ES256 は
  `*-issued-es256.json`。改竄・aud 不一致・nonce 不一致・登録したのと違うアルゴリズム・
  期限切れが正しく弾かれることも確認する。まだ作っていない ES256 のフィクスチャはスキップする
- `test/es256.test.mjs` — Node の WebCrypto でテストの中で作った ES256 のトークン。どの実装も
  発行しないもの — RS256 を登録したのに EC 鍵、ES256 を登録したのに RSA 鍵、P-256 以外の曲線、
  64 バイトの `r ‖ s` でない署名 — も試す。EC 鍵の RFC 7638 の入力も確かめる
- `test/cross-implementation.test.mjs` — 同じ検証を、**その時点の** Swift ビルドが RS256 と
  ES256 で発行したトークンに対して行う。フィクスチャが古くなって相互運用性の後退を見逃すのを防ぐ。
  SIOPKit をビルドできない環境では自動でスキップされ、ES256 に応えられないビルドでは ES256 の分だけ
  スキップされる
- `test/state.test.mjs` — トークンの外側で行う `state` の照合
- `test/pending.test.mjs` — 一つのリクエストに受け入れる応答は一つだけ。二つのタブが同時に取りに
  行っても変わらない。控えの確認と削除は、同じオリジンのすべてのタブが共有する Web Lock の中で行い、
  Web Locks が無いブラウザではどの応答も受け入れない。一度受け入れた nonce は、そのトークンが
  有効な間は、ほかにいくつ受け入れても、控えが書き戻されても、二度と受け入れない
- `test/callback.test.mjs` — 結果画面そのものを、DOM・ストレージ・ロックの代役で動かす。判定は
  一度だけ。検証やロックを待つ間に言語や照合を切り替えても、受け入れを失わず、差し替えた期待値で
  成功と示すことも受け入れることもない。フラグメントが変われば、古い応答では受け入れずに読み込み直す
- `test/app.test.mjs` — リクエスト画面が控えを書くのは値が変わったときだけ。言語を切り替えても
  使い終わったリクエストは戻らず、別のタブが控えを消したという遅れた通知で新しい控えを上書きしない
- `test/request.test.mjs` — リクエストそのものに対する仕様の規則。3.2.2.1 が http の
  `redirect_uri` を許すのはネイティブアプリだけで、ホストも仕様が挙げる3つ — `localhost`・
  `127.0.0.1`・`[::1]` — に限られる。この RP は Web ページなので、自分の既定値にも警告を出す。
  署名アルゴリズムを `registration` から読み取り、書き込む方法も確かめる

フィクスチャの更新は `test/fixtures/regenerate.sh`(Swift と JDK が必要)。

iOS アプリまで含めた end-to-end テストは
`ios/SIOPApp/UITests/EndToEndRPTests.swift`(このサーバの起動が前提)。

## ホスティング

サーバは `$PORT` からポートを受け取り、ページは読み込まれた URL から `client_id` と
`redirect_uri` を導出する。TLS を終端してポートを渡す環境なら設定なしで動く。`Dockerfile` が
そのままイメージになる。

```
gcloud run deploy siop-rp --source rp --allow-unauthenticated
```

スマホやタブレットで試すなら、ホストしてしまうのが現実的。証明書が端末の信頼済みのものになる。

### Terraform で建てる

`deploy/gcp/` に同じ構成を Terraform で書いてある — Cloud Run のサービス、イメージの置き場、
それらに要る API。何を作ったかが記録として残る。Terraform は1つのディレクトリの `.tf` をすべて
1つの構成として読むので、クラウドごとに `deploy/` の下にディレクトリを分ける。

```
rp/deploy/gcp/deploy.sh <gcp-project> [region]     # region の既定は asia-northeast1
```

Cloud Run は amd64 で動き、Mac は arm64 でビルドするので、イメージは Cloud Build で作り、
コミットとビルドごとに一意な接尾辞でタグを付ける。Cloud Run にはタグではなくイメージのダイジェストを
渡すので、動くのはビルドしたイメージそのものになる。スクリプトは最初に Terraform が API を扱うのに
使う2つ(Cloud Resource Manager と Service Usage)を有効にし、イメージの置き場を作るために一度 apply し、
ビルドして、もう一度 apply する。apply は確認なしで進む — スクリプトを実行することが承認になる —
ので、何が変わるかを先に見たいときは `deploy/gcp/` で `terraform plan` を実行する。RP の URL は
そこで `terraform output url` を実行すると出る。

状態ファイルは `deploy/gcp/` に置き、コミットしない。スクリプトが最後のデプロイの
プロジェクト・リージョン・イメージを書き出す `deploy.auto.tfvars` も同じ扱い。これにより `deploy/gcp/` で
`terraform plan` や `terraform destroy` を引数なしで実行できる。`destroy` で全部片付くが、
API は有効のまま残る。スクリプトは `terraform.tfvars` には書かない。サービス名など自分の設定は
そこに書けば、デプロイしても残る。`terraform.tfvars.sample` がその見本で、スクリプトを使わずに
Terraform を動かすときにも使う。

## 既知の制約

- **既定のブラウザで開くこと。** OP は `redirect_uri` を開いて応答を返すが、iOS は https を
  既定ブラウザに渡すため、リクエストを始めたブラウザに戻す方法が無い。別のブラウザで始めると
  応答が届かず、nonce / state を保持している localStorage も参照できないため照合に失敗する
  (誤って成功する方向には倒れない)。
- **既定の `redirect_uri` 自体が仕様の外にある。** 3.2.2.1 は Implicit Flow での http を、
  ネイティブアプリが localhost・ループバックアドレスを使う場合を除いて禁じている。この RP は
  Web ページなので、`http://localhost:8080/callback.html` はその例外に入らない。リクエスト画面は
  毎回そう警告する。仕様どおりに試すには、RP を https でホストする。
- 検証には secure context が要るので、LAN アドレスの平文 http ではページは開いても検証できない。
  デスクトップのブラウザなら `--tls` で足りるが、iOS では足りず、RP をホストするか証明書を端末に
  信頼させる必要がある。
