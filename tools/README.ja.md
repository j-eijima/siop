# ツール

[English](README.md) | **日本語**

ドキュメントの検査と push の関門のためのスクリプト。プロジェクトの進め方に関するもので、SIOP そのものとは
関係しない。

- `check-docs.py` は英語と日本語のドキュメントの対を検査する。CI でも動く。
- `install-hooks.sh`・`hooks/`・`test-pre-push.sh` は下の push 前のレビューの関門
  ([0007](../docs/decisions/0007-push-reviewed-by-the-other-agent.md))。

## push 前のレビューの関門

```
tools/install-hooks.sh
```

以下の方針で動作する pre-push フックを入れる。

| push 元 | レビュー |
|---|---|
| Claude Code | Codex の adversarial review。承認が必要 |
| Codex | レビューなし (通常・adversarial ともに実行しない) |

Codex は `CODEX_THREAD_ID` または `CODEX_SESSION_ID`、Claude Code は
[`CLAUDECODE=1`](https://code.claude.com/docs/en/env-vars) で検出する。明示的な `PUSH_AGENT` を
優先する。通常のターミナルから実行する場合や、エージェントの入れ子で両方の情報が残る場合は、
適用する方針を指定する。

```sh
PUSH_AGENT=codex git push   # レビューなし
PUSH_AGENT=claude git push # Codex がレビュー
```

push 元が不明・曖昧な場合は拒否する。この情報は方針の選択に使い、コミットの作成者を証明する
ものではない。Codex からの push はスキップをログに表示し、companion プラグインも不要。
ブランチ削除と変更のない ref はレビュー・push 元の検出ともに不要。

Claude Code からの push は、正常に完了した Codex レビューの構造化された `approve` だけを
通す。実行失敗・解析できない結果・レビュアの未導入では拒否する。レビュアはベースと
チェックアウト中の HEAD を比較するので、このレビュー経路では HEAD の fast-forward と、
送信先が広告するベースのある新規ブランチだけが対象になる。`tools/test-pre-push.sh` が
振り分け・スキップ・レビューの拒否条件を、レビュアをスタブ化した使い捨てリポジトリで検査する。

ローカルの Codex CLI を各自の認証情報で動かすためレビューは CI では動かせず、フックを
入れたマシンだけが対象になる。フックは clone に含まれないので clone ごとに一度インストーラを
実行する。個別に意図して無視する場合は `git push --no-verify`。

このゲートにプロジェクト固有の部分は無い。他で使うときは `tools/hooks/`、
`tools/install-hooks.sh`、`tools/test-pre-push.sh` をコピーすればよく、スクリプトには git・node・sh
が必要。Claude Code からのレビュー経路には、認証済みの Codex CLI と companion プラグインも
必要。companion は `CODEX_COMPANION`、Git config の `codex.companion` の順に優先し、
指定がなければ `~/.claude/plugins/cache/openai-codex/codex/*/scripts/codex-companion.mjs` の
導入済み最新版を使う。
