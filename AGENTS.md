# MacDirStat

Based on [`phalladar/MacDirStat`](https://github.com/phalladar/MacDirStat) (MIT), extended with workstation storage providers, confirmed Move-to-Trash, classic WinDirStat 3-pane layout toggle, and a `--json` CLI (`mac-dirstat-cli`).

## Rules

1. **System of record** — GitHub issues and PRs on `vinnie357/MacDirStat` (private). Upstream remote is `https://github.com/phalladar/MacDirStat.git` (`upstream/main`).
2. **Gates** — `mise run ci` runs `check` (author, commit attribution, and `gitleaks`), `build` (`swift build`), and `test` (`swift test`).
3. **Commits** — Commit as `Vinnie Mazza <vinnie.mazza@gmail.com>` with single-line Conventional Commit subjects under 50 characters and no attribution or tool footers.
4. **Safety** — `SafeDeleteService` defaults to dry-run (`dryRun: true`), moves filesystem items to the macOS Trash (`FileManager.trashItem`) rather than `rm -rf`, hard-refuses protected system roots (`/`, `/System`, `/Library`, `/Applications`, `/Users`, `$HOME`, `/private`, `/private/tmp`), and logs every applied action to `~/.local/state/mac-dirstat/actions.log`.
5. **Manifest-gated caches** — `DevCacheClassifier` tags `target` only when a sibling `Cargo.toml` exists (or under `~/.local/state`), and `_build` / `deps` only when a sibling `mix.exs` exists.
6. **Subprocess isolation** — Providers call external binaries (`container`, `docker`, `tmutil`, `git`) exclusively through the injected `CommandRunning` protocol so unit tests run deterministically with `FakeCommandRunner`.
