# Tools

**English** | [日本語](README.ja.md)

Scripts that check documentation and gate pushes. They are about how the project is worked on, not
about SIOP.

- `check-docs.py` checks the English and Japanese documentation pairs; CI runs it.
- `install-hooks.sh`, `hooks/` and `test-pre-push.sh` are the pre-push review gate below
  ([0007](../docs/decisions/0007-push-reviewed-by-the-other-agent.md)).

## The pre-push review gate

```
tools/install-hooks.sh
```

Installs a pre-push hook with the following policy:

| Push origin | Review |
|---|---|
| Claude Code | Codex adversarial review; approval required |
| Codex | No review (neither ordinary nor adversarial) |

The hook detects Codex through `CODEX_THREAD_ID` or `CODEX_SESSION_ID`, and Claude Code through
[`CLAUDECODE=1`](https://code.claude.com/docs/en/env-vars). An explicit `PUSH_AGENT` takes
precedence. From a plain terminal, or when nested agents leave both sets of markers, specify
which policy to apply:

```sh
PUSH_AGENT=codex git push   # No review
PUSH_AGENT=claude git push # Codex reviews
```

Unknown or ambiguous origins are refused. These markers select a policy, not establish
commit authorship. Codex-originated pushes log the skip and do not require a companion plugin.
Deletions and unchanged refs need no review or origin detection.

For Claude-originated pushes, only a successful Codex review with a structured `approve`
verdict allows the push. Failed runs, unparseable results, and a missing reviewer block it.
The reviewer compares a base against the checked-out HEAD, so this review path accepts only
fast-forward changes at HEAD, and new branches with a baseline advertised by the destination.
`tools/test-pre-push.sh` checks the routing, skips, and review gate against a scratch repository
with the reviewer stubbed.

The hook drives the local Codex CLI under your own credentials, so the review cannot run in CI
and only guards machines where the hook is installed. Hooks are not cloned; run the installer
once per clone. Override a single push deliberately with `git push --no-verify`.

Nothing in the gate is specific to this project. To use it elsewhere, copy `tools/hooks/`,
`tools/install-hooks.sh` and `tools/test-pre-push.sh`; the scripts require git, node and sh.
The Claude-originated review path also needs the authenticated Codex CLI and its companion
plugin. Companion lookup uses `CODEX_COMPANION` first, then `codex.companion` in Git config,
otherwise the newest installed version under
`~/.claude/plugins/cache/openai-codex/codex/*/scripts/codex-companion.mjs`.
