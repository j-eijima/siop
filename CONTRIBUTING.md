# Contributing

**English** | [日本語](CONTRIBUTING.ja.md)

Issues and pull requests are welcome. What the project is, and what each part does, is in the
[README](README.md); this page is about taking part.

## Before you start

Read the README's sections on the pure and applied examples and on how this relates to SIOPv2 and
OpenID4VP. The pure example implements OpenID Connect Core 1.0 Section 7 as it is; a change that
alters its messages belongs in an applied example, or is a new decision.

Many choices that look like obvious improvements were made on purpose. The numbered records in
[docs/decisions/](docs/decisions/) say why; the index is
[.claude/skills/siop-decisions/SKILL.md](.claude/skills/siop-decisions/SKILL.md). If you want to
reverse one, say so in the issue or pull request: a reversal is a new record, not an edit of the old
one ([0010](docs/decisions/0010-records-appended-facts-corrected.md)).

## Where a change is written down

| What | Where |
|---|---|
| How an app should behave, and what counts as accepted | [docs/specs/](docs/specs/), only what a person checks by hand |
| Why a design is the way it is | a new numbered record in [docs/decisions/](docs/decisions/), plus a row in the index |
| What exists and how to run it | the README of that directory |

## Tests

Run the suites for what you touched; the commands are in the README's "Running it" section and in
each directory's README. CI runs the documentation check, the RP tests, SIOPKit and the Android
build and unit tests. Verification is always handed to another implementation: a token one
implementation issues must pass the shared RP in `rp/`
([0002](docs/decisions/0002-verification-across-implementations.md)).

## Documentation in two languages

Documentation is kept in English and Japanese, and English is canonical. **You may write either
language alone.** The maintainer adds the other before merging. CI's `python3 tools/check-docs.py`
fails while a pair is incomplete; that is expected on your pull request and is fixed before merge.
Commit messages are in English.

## The pre-push review gate is not for you

`tools/install-hooks.sh` installs a hook that reviews pushes by the maintainer's coding agents
([tools/README.md](tools/README.md)). It refuses a push whose origin it cannot tell, so do not
install it in your clone. Push to your fork and open a pull request as usual.
