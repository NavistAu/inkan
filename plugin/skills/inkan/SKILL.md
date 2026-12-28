---
name: inkan
description: Use when integrating a tool, script, or workflow with inkan (macOS Touch ID approval UI); when building `inkan open` request JSON (including `use.items[i].detail` blocks for `kv`, `prose`, `file`, and `diff` views); when sealing or unsealing Secure Enclave blobs (`inkan key`, `inkan seal`, `inkan open`); or when debugging inkan exit codes, scrutiny levels, `--lock`/vault binding, or `inkan agent` sandbox socket (`agent.sock`) issues.
---

# inkan

`inkan` seals and unseals data with a macOS Secure Enclave key and shows an unmistakable Touch ID approval window with full process ancestry, speaker-coloured agent reason, vault/item binding, and an optional disk-verified item detail companion window.

## CLI quick reference

```sh
inkan key new|list|rm [id]                                # key new never prompts
inkan seal --label L --class master|secret [--key id]     # stdin -> base64 blob; never prompts
           [--service S --account A --vault V] [--lock]
inkan open                                                # stdin: request JSON; stdout: plaintext
inkan agent                                               # LaunchAgent that prompts for Touch ID
inkan menu                                                # menu bar queue & settings app
```

- **Binary location:** callers invoke `Inkan.app/Contents/MacOS/inkan` (or `inkan` on `PATH` if installed).
- **Exit codes:** `0` ok · `1` helper failed (`internal`, `bad_blob`) · `2` malformed request (`bad_request`) · `3` nobody approved (`cancelled`, `timeout`, `unavailable`) · `4` key gone (`key_invalid`) or wrong caller (`wrong_caller`). Errors are one JSON line on stderr.

## `inkan open` request JSON

Parsing is **strict**: any unknown key at any level fails with exit `2` (`bad_request`).

```json
{
  "v": 1,
  "blob": "<base64-sealed-blob>",
  "use": {
    "verb": "sign",
    "service": "kit-lint",
    "for": "kit-lint approve",
    "reason": "Sign 2 kit-lint exemptions for svc.backup",
    "items": [
      {
        "vault": "svc.backup",
        "item": "svc.backup/kit.yaml",
        "field": "core.unmigrated-kit (exp 2027-03-15)",
        "detail": [ ... ]
      }
    ]
  }
}
```

- **Top-level fields:** `v` (must be `1`), `blob` (base64 string) **or** `blobs` (1–32 base64 strings; stdout becomes a JSON array of base64 plaintexts), optional `scope` (`"command"`), optional `use`.
- **`use` fields:**
  - `verb` (required): `"read"`, `"write"` (edit), `"sign"`, `"decrypt"`, `"create"`, `"delete"`, `"move"`.
  - `service` (optional): overridden by the sealed blob's `--service` if the blob was bound to a vault.
  - `items` (0–200): each object allows `vault` (required, non-empty), `item` (required, non-empty), `account` (optional), `field` (optional, displayed truncated at 64 chars), `verb` (optional; only allowed when `use.verb` is a write kind: `create`, `write`, `delete`, `move`), and `detail` (optional; 1–16 blocks).
  - `everything` (optional bool): forces **Full** scrutiny and shows `"Everything"`.
  - `for` (optional string): program name the secret/approval is for (basename only; slashes stripped).
  - `command` (optional array of up to 32 strings).
  - `reason` (optional string): shown in the top speaker-coloured banner (cleaned to 1 line, max 140 chars; always treated as the caller's word).

## Item detail blocks (`use.items[i].detail`)

Attach `detail` when an item needs more than a 64-character summary (metadata, prose, file context, or a diff). Items with `detail` get a `›` chevron in the main panel, open in a **separate docked companion window** beside the 790 pt core panel, are **never merged** with other rows sharing the same `item` name, and are **never written** to `queue/` or `log.jsonl`.

Every block has `"type"` (required) and optional `"title"` (max 64 chars).

### 1. `kv` — Key-value metadata (`From caller`)
```json
{
  "type": "kv",
  "title": "Exemption",
  "entries": [
    { "key": "Rule", "value": "core.unmigrated-kit" },
    { "key": "Expires", "value": "2027-03-15" },
    { "key": "Reason", "value": "Temporary exemption prior to svc.backup migration" }
  ]
}
```
- `entries`: 1–32 objects (`key` non-empty, max 64 chars; `value` multi-line string, max 1024 UTF-8 bytes).

### 2. `prose` — Multi-line text (`From caller`)
```json
{
  "type": "prose",
  "title": "Notes",
  "text": "Explains why this approval is needed."
}
```
- `text`: non-empty string, max 4096 UTF-8 bytes.

### 3. `file` — Disk-verified file excerpt (`✓ Verified on disk`)
```json
{
  "type": "file",
  "title": "File Context",
  "path": "/Users/me/ws/infra/svc.backup/kit.yaml",
  "start_line": 10,
  "end_line": 18,
  "highlight": [13],
  "sha256": "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"
}
```
- **Do not send file contents** — `inkan` reads the file from disk itself (local regular files <= 2 MiB, non-blocking async with 2 s timeout, rejects evicted iCloud files / non-local mounts / FIFOs / binaries), resolves symlinks to display the canonical `~/...` path, and applies Monokai syntax highlighting inferred from the filename/extension (YAML, JSON, Python, Swift, Go, Shell/Makefile/Dockerfile, HCL/Terraform, TOML, Markdown).
- `path`: required absolute path (`/` prefix, <= 1024 bytes).
- `start_line`, `end_line`: 1-based integers, `end_line >= start_line`, span <= 200 lines.
- `highlight`: optional array of up to 32 positive 1-based line numbers (marked with `▶` and a highlight band).
- `sha256`: optional 64-char lowercase hex SHA-256 of the whole file. On mismatch, `inkan` flags `◆ SHA-256 mismatch` in red and still shows the actual disk lines below.

### 4. `diff` — Unified diff, optionally anchored to disk
```json
{
  "type": "diff",
  "title": "Change",
  "path": "/Users/me/ws/infra/svc.backup/kit.yaml",
  "anchor": "after",
  "sha256": "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855",
  "text": "@@ -11,4 +11,5 @@\n   name: \"svc.backup\"\n+  # kit-lint:allow core.unmigrated-kit\n-  legacy: false\n+  legacy: true\n"
}
```
- `text`: required non-empty unified diff (max 32768 UTF-8 bytes, max 400 lines).
- `path` + `anchor` (`"before"` for a proposed unapplied patch, `"after"` for an already-edited working-tree file) are optional, but **must be provided together**; `sha256` requires `path`.
- When anchored, `inkan` enforces strict unified-diff grammar (optional `---`/`+++` before the first `@@`, exact hunk line counts, no stray lines outside hunks) and compares **raw lines** (preserving real tabs and checking for hidden/bidi characters) against disk before display sanitisation. Always prefer anchored `file` / `diff` blocks with `sha256` when inspecting real workspace files so the user gets verified ground truth instead of `From caller`.

## Security, binding & sandbox rules

- **Vault binding (`--service --account --vault`):** `inkan open` refuses any request whose `use.items` vaults don't exactly match the sealed blob(s)' bound vaults, and overrides `use.service` with the sealed service.
- **Caller lock (`--lock`):** restricts unsealing to the exact designated requirement of the binary that sealed the blob. Requires hardened runtime (`--options runtime`) with no code-injection entitlements (`get-task-allow`, `allow-dyld-environment-variables`, `disable-library-validation`), and the caller must not `exec` after launching `inkan`.
- **Scrutiny levels:** shells and interpreters (`python3`, `zsh`, `bash`, `node`, `make`, `git`, `uv`, …) are always **Full** scrutiny (1.5 s Touch ID cooldown) and never recorded in `seen.json`.
- **Sandboxed callers:** allow only the Unix socket file `~/Library/Application Support/inkan/agent.sock` (not the parent directory). `inkan agent` verifies the connecting `inkan` binary via audit token and resolves the caller's parent process tree.
- **Window controls (for users):** `↑`/`↓` or `j`/`k` selects items, `Space`/`Enter` toggles details, `→`/`l` opens, `←`/`h` closes, `PageUp`/`PageDown` scrolls, and `Esc`/`Cmd-.` **always denies** the entire prompt. Only the Touch ID sensor approves.
