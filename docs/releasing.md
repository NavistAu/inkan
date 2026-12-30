# Release Checklist

Step-by-step process for cutting a new `inkan` release.

## Prerequisites

- All feature work for the release is merged to `main` and CI + Audit are green.
- Version bump and changelog (steps 1–3) are prepared on a branch off `main` (e.g. `prep/vX.Y.Z`) and merged via PR into `main`.

## 1. Version Bump

One command rewrites every version touchpoint:

```sh
./scripts/set-version X.Y.Z            # preview first with --dry-run
```

This updates `VERSION`, `adapters/op/main.go`, and all 5 `plugin/` manifests. Each edit is count-guarded: if any file's match count has drifted, the script aborts before writing anything.

`CHANGELOG.md` is intentionally **not** touched — write release notes by hand (next step).

## 2. Changelog

Add or finalise the `## [X.Y.Z] - YYYY-MM-DD` section at the top of `CHANGELOG.md` following Keep a Changelog format (`Added`, `Changed`, `Fixed`, `Removed`).

## 3. Documentation

Verify user-facing docs reflect the release:

- `README.md` — UI screenshots/callouts, CLI usage, `inkan-op` adapter notes, plugin install table.
- `plugin/skills/inkan/SKILL.md` — request JSON schema, detail blocks, exit codes.

## 4. Release Prep PR → `main`

Commit steps 1–3 on `prep/vX.Y.Z`, push, and open a PR into `main`.

**Release PR body rules:**

- **Breaking changes go first.** State clearly what changed and what integrators or users need to update in request JSON, CLI flags, or scripts.
- **Write for an end user, not an implementer.** Explain *what* the feature does for someone approving requests in `inkan` and *why* they'd care — avoid internal jargon unless a user directly configures it.
- **Group by user-facing theme with `####` headings**, not a single dense wall of terse bullets.
- **Stay concrete and scannable.** Name the command, flag, keyboard shortcut, or request field the user actually touches, and link to `CHANGELOG.md` for full technical details (never use `--fill` or dump raw changelog paragraphs).

```sh
git push -u origin prep/vX.Y.Z
gh pr create --base main --head prep/vX.Y.Z --title "Release vX.Y.Z" --body-file - <<'EOF'
## Release vX.Y.Z

### Breaking Changes (pre-1.0)
- ...

---

### What's New

#### <User-facing theme>
...

Full technical details in [`CHANGELOG.md`](https://github.com/NavistAu/inkan/blob/main/CHANGELOG.md).
EOF
```

`main` is protected: wait for CI and Audit (`govulncheck`, workflow SHA pins) to pass before merging.

## 5. Release Pipeline

Merging the version bump to `main` automatically triggers `.github/workflows/release.yml` when `vX.Y.Z` is not yet tagged (and the repo is public):

1. Verifies the full Swift + Go test suite and build on `macos-latest`.
2. Creates the GitHub Release `vX.Y.Z` with `inkan-vX.Y.Z-src.tar.gz` and `SHA256SUMS`.
3. `NavistAu/homebrew-tap`'s pull-based `Sync Formulas` workflow updates `Formula/inkan.rb` automatically within 30 minutes (or trigger manually with `gh workflow run sync-formulas.yml -R NavistAu/homebrew-tap -f formula=inkan`).

## 6. Verify Publish

- **GitHub Release:** `gh release view vX.Y.Z --repo NavistAu/inkan`
- **Homebrew:** `brew info NavistAu/tap/inkan`
