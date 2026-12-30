# inkan

**Purpose-built macOS Touch ID approval UI for AI agents — so you always know *which* agent is asking, *what* it wants, and *why*.**

`inkan` is a zero-dependency macOS app that seals and unseals data with a Secure Enclave key and presents its own unmistakable biometric approval window. *(Named after **inkan** (印鑑) — the Japanese personal seal stamped to authorize an official action.)* Built by **[Navist](https://navist.com.au)** as the human approval layer of the **[Navist Secrets Ecosystem](https://navist.com.au/case-studies/setec-astronomy)** (alongside **[shuhi](https://github.com/NavistAu/shuhi)**, **[ffsop](https://github.com/NavistAuLabs/ffsop)**, **[daihitsu](https://github.com/NavistAuLabs/daihitsu)**, **[ironbark](https://github.com/NavistAu/ironbark)**, and our OpenBao/Vault engines).

![Anatomy of an inkan approval window with numbered callouts explaining the reason banner, process ancestry tree, bound vault and item, biometric-only Touch ID sensor, and unconditional DENY bar](docs/assets/inkan-ui-anatomy.png)

## Why the UI itself is a safety guard

When you run AI coding agents locally, standard biometric dialogs break down as a security boundary. Here is what you actually see on macOS when an agent requests a secret through a terminal or `tmux`:

| Default macOS Touch ID | 1Password Desktop Prompt |
| :---: | :---: |
| ![Default macOS Touch ID dialog showing only swift-frontend trying to unlock vault Infra](docs/assets/compare-macos-touchid.png) | ![1Password Desktop prompt showing only Allow tmux to get CLI access](docs/assets/compare-1password-touchid.png) |
| Names only the leaf binary (`swift-frontend` / `Terminal`) — zero idea *which* agent or *which* item, and pops straight over your cursor. | Blames `tmux`, grants broad CLI access without naming the vault, item, or reason, and steals focus mid-keystroke. |

| Question you need answered before touching the sensor | Default macOS Touch ID | 1Password Desktop Prompt | **inkan** |
| --- | --- | --- | --- |
| **Is an agent asking, or am I?** | Shows only `Terminal` or leaf binary | Shows `Allow tmux to get CLI access` | Shows the **full process ancestry**, agent icon, session name, and workspace directory |
| **Which exact vault, item, and field?** | Never shown | Not shown (grants broad CLI access) | Names the **service, vault, item, and field** — cryptographically bound to the sealed blob |
| **Read vs. create / edit / move / delete?** | No distinction | No distinction | Colour-coded badges per operation across batched writes |
| **Why is it asking right now?** | Generic string | Generic string | Speaker-coloured **reason banner** from the requesting agent (`SHUHI_REASON`) |
| **Can I inspect the actual file or diff before signing?** | Never | Never | Optional **disk-verified companion detail window** with Monokai syntax highlighting |
| **Can an agent steal focus or rush your finger?** | Pops straight over your cursor | Pops straight over your cursor | **Queue-first** in the menu bar; opens only when you summon it; **1.5 s sensor cooldown** on elevated or rapid prompts |

**The safety rule this unlocks:** Because `inkan` is visually unmistakable, **any non-Inkan Touch ID prompt that pops up while an agent is working should be denied immediately.** Your muscle memory becomes a real security boundary.

## Visual tour

### Disk-verified item detail view (for code, diffs & exemptions)
When a caller attaches structured `detail` blocks (`kv`, `prose`, `file`, `diff`) to an approval item, clicking the row or pressing `Space`/`Enter` opens a separate docked companion window without mutating the core panel or its `DENY` bar. `inkan` reads local `file` snippets and anchored `diff` hunks directly from disk itself (with optional SHA-256 verification and Monokai syntax highlighting), so you never have to take the submitter's word on file contents:

![inkan showing a kit-lint exemption prompt alongside its docked companion detail window with Monokai syntax highlighting and disk verification badges](docs/assets/inkan-detail-view.png)

Navigate items with `↑`/`↓` or `j`/`k`, toggle details with `Space`/`Enter`, open/close with `→`/`l` and `←`/`h`, scroll with `PageUp`/`PageDown`, and press `Esc` or `Cmd-.` at any time to deny the entire prompt immediately.

### Full process ancestry — who actually asked?
Expand the process tree on the left to trace every hop from your terminal through the agent, task runner, **[shuhi](https://github.com/NavistAu/shuhi)**, and **[ffsop](https://github.com/NavistAuLabs/ffsop)** down to the claimed target command:

![inkan showing expanded process ancestry from Ghostty through agent, shuhi, ffsop, and terraform](docs/assets/inkan-process-tree.png)

### Batched writes in one clear window
When an agent queues multiple secret writes (`shuhi begin` … `shuhi commit` through `inkan-op`), `inkan` previews every create (`+`), edit (`✎`), move (`→`), and delete (`🗑`) across vaults before a single touch:

![inkan showing a batched multi-vault write preview with create, edit, move, and delete operations](docs/assets/inkan-batch-writes.png)

## Agent Skill & Integrator Setup

`inkan` is built primarily for tool authors and integrators (like `shuhi`, `ffsop`, `inkan-op`, and internal signing tools). This repo ships an agent skill in [`plugin/skills/inkan/SKILL.md`](plugin/skills/inkan/SKILL.md) covering the exact `inkan open` JSON contract, `use.items[i].detail` blocks, vault/`--lock` binding, exit codes, and `agent.sock` sandbox rules.

Install the plugin/skill for your harness from a local clone of `inkan`:

| Harness | Install command |
| --- | --- |
| **Claude Code** | `claude plugin add /path/to/inkan/plugin` |
| **Antigravity CLI** | `ln -s /path/to/inkan/plugin/skills/inkan ~/.gemini/config/skills/inkan` |
| **Gemini CLI** | `gemini extensions install /path/to/inkan/plugin` |
| **Codex / Cursor** | Copy or symlink `plugin/skills/inkan` into your workspace or user skills directory |

## Quick reference

Design doc: [docs/design/sealing-helper.md](docs/design/sealing-helper.md) · Known gaps: [ROADMAP.md](ROADMAP.md).

```sh
inkan key new|list|rm [id]                                # key new never prompts
inkan seal --label L --class master|secret [--key id]     # stdin -> blob (base64); never prompts
           [--service S --account A --vault V] [--lock]
inkan open                                                # stdin: request JSON; stdout: plaintext
inkan agent                                               # the LaunchAgent that asks for Touch ID
inkan menu                                                # the menu bar queue & settings app
```

**Exit codes:** `0` ok · `1` helper failed (`internal`, `bad_blob`) · `2` malformed request (`bad_request`) · `3` nobody approved (`cancelled`, `timeout`, `unavailable`) · `4` key gone (`key_invalid`) or wrong caller (`wrong_caller`). Errors are one JSON line on stderr.

A request waits for you with no time limit; a caller that exits takes its request with it. With `inkan agent` running, requests wait in the queue until you summon the window. The window never steals keyboard focus unless you summoned it (then `Esc` denies). Only the Touch ID sensor approves.

## Build & test

Needs Xcode Command Line Tools on **macOS 12+** (no Xcode project, zero third-party dependencies):

```sh
make             # build/Inkan.app, ad hoc signed; callers run Inkan.app/Contents/MacOS/inkan
make test        # 113 unit tests + e2e suite + release-binary check (software key, no Touch ID)
make render      # build/render/*.png: every layout, light, dark, and Increase Contrast
make fuzz        # seeded fuzzer on the test build: FUZZ=60 SEED=7
make mutate      # mutation testing on decision code (~30 min)
make op          # build/inkan-op + build/inkan-op-sdk (official 1Password SDK adapter)
make test-op     # test suite for adapters/op (fake Inkan + fake SDK, no Touch ID)
make icon        # redraws Resources/Inkan.icns from scripts/icon.py (needs uv)
scripts/try.sh   # interactive manual test with Touch ID on a throwaway key
```

## Official 1Password SDK adapter (`adapters/op` → `inkan-op`)

`adapters/op/` ships **`inkan-op`**, a lightweight Go bridge that uses 1Password's official Go SDK (`onepassword-sdk-go` desktop app integration) over a warm local daemon (`inkan-op serve`) so every read, write, and batched **[shuhi](https://github.com/NavistAu/shuhi)** `commit` is gated by **Inkan** — with zero reverse-engineered SQLite code and without `op`'s per-command cold start or double-prompting:

```sh
make op                                              # builds build/inkan-op and build/inkan-op-sdk
inkan-op serve --account "My Account"                # or install contrib/au.com.navist.inkan-op.serve.plist
inkan-op connect                                     # one Inkan touch to connect 1Password desktop
inkan-op read "op://Infra/cloudflare-api/token"      # reads through Inkan's agent-aware prompt
inkan-op get  "op://Infra/cloudflare-api"            # item fields JSON
inkan-op tool batch                                  # shuhi @tool batch protocol
```

`inkan-op` stays hardened (`--options runtime`) so Inkan can cryptographically lock one-time challenge keys to it, while `inkan-op-sdk` (spawned only by `inkan-op serve` after verifying its parent executable) holds the warm 1Password desktop session. When **[ffsop](https://github.com/NavistAuLabs/ffsop)** (our read-only SQLite accelerator) is installed on `PATH`, `inkan-op read` and `inkan-op get` automatically fast-path through `ffsop` for ~30× faster local reads (set `INKAN_OP_NO_FFSOP=1` to force the SDK daemon).

## What a seal can tie down

- `--service --account --vault`: binds where the secret belongs. `open` refuses any request naming another vault, so the vault shown in the window is the sealed one — not the caller's word.
- `--lock`: only the program that sealed the blob may open it; any other caller is refused with no window. Tied to the caller's designated requirement (for an ad hoc signature, that exact build). A caller that `exec`'d after starting `inkan` is also refused, and the caller must use the hardened runtime with no code-injection entitlements (`get-task-allow`, `allow-dyld-environment-variables`, `disable-library-validation`).

`open` accepts `blob` or `blobs` (multiple blobs under one touch; returns a JSON array of base64).

**Threat-model boundary:** Does not stop a program already running as your user from replacing `inkan` itself or invoking the Secure Enclave key handle directly with its own prompt — though it still requires your finger, and any non-Inkan prompt is your visual cue to deny.

## Data & state

Stored in `~/Library/Application Support/inkan/` (override with `INKAN_DIR`):

- `keys/<id>.key`, `keys/default`: Secure Enclave key handles (useless off this Mac)
- `seen.json`: callers that have previously had a secret released
- `log.jsonl`: last 500 requests and outcomes (names only, never secret values or detail payloads)
- `queue/`: pending requests waiting for their window (names only)
- `config.json`: menu bar & window behaviour settings
- `providers/`: Unix sockets of companion services reporting status to the menu bar
- `agent.sock`, `agent.lock`: the LaunchAgent's socket (`0600`) inside a `0700` directory

`Inkan.app` is an accessory app (`LSUIElement`): no Dock icon.

## The agent (`inkan agent`)

Started at login via `contrib/au.com.navist.inkan.agent.plist`, `inkan agent` is the single process that prompts for Touch ID — which also lets **sandboxed callers** (such as Claude Code or Antigravity CLI) request approval safely.

- **Verified client identity:** The client connecting to `agent.sock` must be this exact build of `inkan` (verified via audit token); the requesting caller is that client's parent. Clients from SSH or non-console sessions are refused (`exit 3`, `unavailable`).
- **The agent never holds a secret:** The client sends only the key-unwrapping metadata (never the sealed box); the agent returns the 32-byte key for that blob and drops all Touch ID context and key references as soon as the window closes.
- **Queue-first workflow:** By default, incoming requests wait in the queue and increment the orange badge in the menu bar rather than popping up mid-keystroke. Summon the oldest request via your global shortcut, a click on the menu bar icon, or the menu's Waiting list.
- **Sandboxed callers:** Allow only the socket file (not the directory) — e.g. for Claude Code's `sandbox.network.allowUnixSockets`: `~/Library/Application Support/inkan/agent.sock`.

## The menu (`inkan menu`)

Started at login via `contrib/au.com.navist.inkan.menu.plist`, `inkan menu` shows waiting requests (orange icon + count), companion service status from `providers/`, and recent audit entries. It approves nothing; it only asks the agent to show the window.

**Settings… (`⌘,`)** lets you configure:
- **Global shortcut** to bring the waiting window forward with keyboard focus (`Esc` denies; only the sensor approves).
- **Arrival behaviour:** wait in queue (default), open in background (`⌘Tab`), open forward, or open in background reachable only by shortcut. With VoiceOver active, the window always takes keyboard focus.

## Scrutiny levels

- **Narrow:** A caller approved before, at most 5 items, one account.
- **Broad:** A known caller asking for more than 5 items or multiple accounts (highlighted in amber).
- **Full:** Missing/wildcard stated use, or a new, changed, unsigned, or unprotected caller — flagged beside the caller, with a **1.5 s Touch ID cooldown** before the sensor activates (also enforced for any window appearing within 3 s of a prior approval).

Shells and interpreters (`zsh`, `bash`, `python3`, `node`, `perl`, `ruby`, …) and command runners (`make`, `find`, `git`, `ssh`, `uv`, …) are always **Full** and never recorded as seen, so approving one script never implicitly trusts future scripts.

## Part of the Navist Secrets Ecosystem

- **[shuhi](https://github.com/NavistAu/shuhi)** — least-privilege secret injector, trust review TUI, and leak auditor for agents.
- **[ffsop](https://github.com/NavistAuLabs/ffsop)** — read-only fast local 1Password SQLite reader accelerated under `inkan-op`.
- **[daihitsu](https://github.com/NavistAuLabs/daihitsu)** — USB HID hardware keyboard dongle (`hitsu`) for typing into isolated consoles (Proxmox, PiKVM, BIOS).
- **[ironbark](https://github.com/NavistAu/ironbark)** — OpenBao-backed secrets & policy infrastructure, paired with **[openbao-plugin-secrets-onepassword](https://github.com/NavistAu/openbao-plugin-secrets-onepassword)** and **[openbao-plugin-secrets-voidstar](https://github.com/NavistAu/openbao-plugin-secrets-voidstar)**.

## Licensing

- **Noncommercial use** (personal, hobby, education, non-profit): **[PolyForm Noncommercial License 1.0.0](LICENSE)**.
- **Commercial / workplace use** (starts at $10/year for individuals at work): requires a commercial licence — see **[COMMERCIAL.md](COMMERCIAL.md)**.
- **Contributors:** PRs are accepted under **[CLA.md](CLA.md)**.

---

*Built by **[Navist](https://navist.com.au)** — for more information and the full architecture story, see **[Setec Astronomy](https://navist.com.au/case-studies/setec-astronomy)**.*
