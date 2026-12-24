# 参加するには

[English](CONTRIBUTING.md) | **日本語**

Issue と pull request を歓迎する。プロジェクトが何で、各部分が何をするかは [README](README.ja.md) にある。
このページは参加の仕方について。

## 始める前に

README の「Pure と Applied」と「SIOPv2・OpenID4VP との関係」を読んでほしい。Pure の実装例は OpenID
Connect Core 1.0 の 7章をそのまま実装している。そのメッセージを変える変更は Applied の例に置くか、
新しい判断として扱う。

当然の改善に見える選択の多くは、意図して決めたもの。理由は [docs/decisions/](docs/decisions/) の番号付きの
記録にあり、目次は [.claude/skills/siop-decisions/SKILL.md](.claude/skills/siop-decisions/SKILL.md)。
覆したいときは Issue か pull request でそう書いてほしい。覆すのは新しい記録で、古い記録の書き換えではない
([0010](docs/decisions/0010-records-appended-facts-corrected.md))。

## 変更をどこに書くか

| 何を | どこに |
|---|---|
| アプリがどう振る舞うべきか、どこまでできたら受け入れか | [docs/specs/](docs/specs/)。人が手で確かめるものだけ |
| なぜその設計なのか | [docs/decisions/](docs/decisions/) に番号付きの記録を足し、目次に 1 行加える |
| 何があり、どう動かすか | そのディレクトリの README |

## テスト

触った部分のテストを動かす。コマンドは README の「動かす」と各ディレクトリの README にある。CI は
ドキュメントの検査、RP のテスト、SIOPKit、Android のビルドとユニットテストを動かす。検証は必ず別の実装に
渡す。ある実装が発行したトークンは、`rp/` の共通の RP を通らなければならない
([0002](docs/decisions/0002-verification-across-implementations.md))。

## ドキュメントは 2 言語で

ドキュメントは英語と日本語で持ち、英語を正とする。**どちらか片方の言語だけで書いてよい。** もう片方は
メンテナーがマージ前に書き足す。対が揃うまで CI の `python3 tools/check-docs.py` は落ちるが、pull
request ではそれで構わず、マージ前に直す。コミットメッセージは英語で書く。

## push 前のレビューの関門は参加者向けではない

`tools/install-hooks.sh` は、メンテナーのコーディングエージェントによる push をレビューするフックを入れる
([tools/README.ja.md](tools/README.ja.md))。push 元を判別できないと拒否するので、自分の clone には入れない
でほしい。いつもどおり自分のフォークに push して pull request を出せばよい。
