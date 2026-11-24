# Sealing helper: design

Status: draft for review. Nothing here is built. Working name `inkan` (see [Name](#name)).

A small macOS app that owns a Secure Enclave key, seals and unseals data for
other tools, and asks for Touch ID in its own window: one that says what is
released, to whom, for what and for how long.

## 1. Purpose

### The problem

> theres real value in a good ui that properly communicates the security
> posture you're about to alter. i loathe how op just tells what vault you're
> allowing.

| Prompt | Says | Leaves out |
|---|---|---|
| `op` (desktop app) | the app asking, the account or vault | the item, the field, which program inside that app, how long |
| macOS system dialog (ffsop today) | one sentence ffsop writes: items, `--for`, two ancestors | scope, what is really released, whether the caller is the ffsop you built; no layout, no emphasis |
| opcli's old window (`touchid.m`) | command line, vault-grouped refs with the field highlighted, how long the approval is kept, an orange "full access" variant | who asks beyond the command; anything about the binary; it was also a check the process made on itself |

opcli's window got the content right. It also activated the app with a Dock
icon, and ffsop lost it when the Secure Enclave took over the prompt (735f0fb).
A Touch ID approval belongs to the process that evaluated it, so whatever
draws the window must also do the unseal. A separate helper does both once,
for every caller, and keeps AppKit and a bundle out of ffsop.

### What an approval must show

1. **What is released.** The sealed thing itself, by the label fixed when it
   was sealed: "1Password account password, my.1password.com". Verified.
2. **What it will be used for.** Items, fields, vault, account, as the caller
   states them. A claim.
3. **Who asks.** The program the secret is for (`--for`, a claim), the program
   that called the helper (checked: path, signature, seen before), and the
   process chain above it (checked paths).
4. **Scope.** One command, or a session: for what, until when.
5. **What changes.** One plain sentence: "ffsop can open every vault; it says it
   will read only the item above."
6. **Anything odd.** See the table in section 2.

The rule that orders the window: **a claim is worth what the claimant is
worth.** When the caller is a build the user has approved before, its stated
use is the headline and the released secret is the footnote. When it is not,
the stated use is demoted and the headline is what is really released.

## 2. UI

### Layout

One panel, 460 pt wide, height to fit, no title bar, top to bottom:

1. **Headline**: verb and object in one line (17 pt semibold). Top right: the
   scope chip ("one command", "session · 10 min idle").
2. **Object box**: items grouped by vault and account, `item / field`, field
   in the accent colour (opcli's idea, kept). Up to 8 rows, then scrolls;
   the count is always in the headline.
3. **Who** : three aligned rows, `For`, `Asked by`, `Via`. Each value carries
   its provenance in the secondary colour: "known build", "named by shuhi,
   not checked".
4. **Flags**: zero or more anomaly rows, each glyph + word + sentence.
5. **Posture line**: what is really released and what stays unlocked after.
6. **Action row**: Cancel (left), "Touch ID to allow" and the
   `LAAuthenticationView` glyph (right).

Every string is laid out by the helper from structured fields. No caller text
is shown as prose.

### Risk levels

| Level | When | Treatment |
|---|---|---|
| Narrow | known caller, at most 5 items, one account | neutral panel, accent on fields |
| Broad | known caller and: more than 5 items, or several accounts, or a session scope | amber 4 pt top stripe, `▲ Broad` chip, the reason as a flag row |
| Full | the stated use is everything; or the caller is unknown or changed; or no stated use | red 6 pt stripe, `◆ Full access` chip, headline names the released secret, Touch ID arms after 1.5 s |

Level is never colour alone: stripe, glyph, word and headline all change.
The 1.5 s arming delay on Full is the one piece of friction: a finger already
resting on the sensor must not approve it.

### Flags

| Flag | Trigger | Level |
|---|---|---|
| New caller | caller's code hash never approved before | Full |
| Changed caller | same path, different hash (a rebuild looks like this) | Full, with "rebuilt?" hint and last-approved date |
| Unsigned or broken signature | `SecCode` validation fails | Full |
| `For` not in chain | the named program is not an ancestor | none: shown as "named by X, not checked" (normal for hitsu) |
| Chain hidden | an ancestor is an interpreter | none: shown as `python3 (script not known)` |
| Many items | more than 5 | Broad |
| Remote or headless | SSH session, no window server | no window; exit 3 |

### States

| State | Window | Result |
|---|---|---|
| Pending | as above; Touch ID live (after the delay on Full) | - |
| Mismatch | glyph shakes (system), "Try again", 3 tries then biometry lockout | stays pending, or `unavailable` |
| Approved | glyph ticks, panel fades in 150 ms (none with Reduce Motion) | plaintext, exit 0 |
| Cancelled | closes at once: Cancel, Esc, Cmd-., caller gone, SIGINT/SIGTERM | exit 3 |
| Timed out | closes after 60 s pending; a thin countdown shows for the last 10 s | exit 3 |
| Error | stays 4 s or until dismissed, with the cause and the fix ("Fingerprints changed since this key was made. Run `ffsop signin`.") | exit 1 or 4 |

### Mockups

Single item, hitsu through shuhi (Narrow):

```
┌──────────────────────────────────────────────────────────────┐
│ Read 1 item from 1Password                   ( one command ) │
│                                                              │
│ ┌──────────────────────────────────────────────────────────┐ │
│ │ Private · my.1password.com                               │ │
│ │   hitsu-test / password                                │ │
│ └──────────────────────────────────────────────────────────┘ │
│                                                              │
│ For        hitsu       named by shuhi, not checked         │
│ Asked by   ffsop           known build, approved 212 times     │
│ Via        Hammerspoon › shuhi › ffsop                         │
│                                                              │
│ Unlocks your 1Password account password for ffsop. ffsop can     │
│ open every vault; it says it will read only the item above.  │
│ Nothing stays unlocked afterwards.                           │
│                                                              │
│ [ Cancel ]                           Touch ID to allow  (◉)  │
└──────────────────────────────────────────────────────────────┘
```

Batch for an agent (Broad):

```
┌▲▲▲▲▲▲▲▲▲▲▲▲▲▲▲▲▲▲▲▲▲▲▲▲▲▲▲▲▲▲ amber stripe ▲▲▲▲▲▲▲▲▲▲▲▲▲▲▲▲▲▲┐
│ Read 7 items from 1Password       ▲ Broad    ( one command ) │
│                                                              │
│ ┌──────────────────────────────────────────────────────────┐ │
│ │ Infra · my.1password.com                              5  │ │
│ │   cloudflare-api / token                                 │ │
│ │   b2-backup / keyID                                      │ │
│ │   b2-backup / applicationKey                             │ │
│ │   authentik-admin / password                             │ │
│ │   neon-prod / connection-string                          │ │
│ │ Private · my.1password.com                            2  │ │
│ │   github-pat / token                                     │ │
│ │   npm-publish / token                                    │ │
│ └──────────────────────────────────────────────────────────┘ │
│                                                              │
│ For        claude        in the chain below                  │
│ To run     task deploy   as shuhi states                     │
│ Asked by   ffsop           known build, approved 212 times     │
│ Via        claude › shuhi › ffsop                              │
│                                                              │
│ ▲ Many items   7 secrets go to one command, from 2 vaults.   │
│                                                              │
│ Unlocks your 1Password account password for ffsop. ffsop can     │
│ open every vault; it says it will read only the items above. │
│ Nothing stays unlocked afterwards.                           │
│                                                              │
│ [ Cancel ]                           Touch ID to allow  (◉)  │
└──────────────────────────────────────────────────────────────┘
```

Whole account (Full): here a caller the helper has not seen, so its stated
use is not believed:

```
┌◆◆◆◆◆◆◆◆◆◆◆◆◆◆◆◆◆◆◆◆◆◆◆◆◆◆◆◆◆◆◆ red stripe ◆◆◆◆◆◆◆◆◆◆◆◆◆◆◆◆◆◆◆┐
│ Unlock your whole 1Password account      ◆ Full access       │
│                                                              │
│ ┌──────────────────────────────────────────────────────────┐ │
│ │ ◆ Every item in every vault                              │ │
│ │   account  my.1password.com                              │ │
│ └──────────────────────────────────────────────────────────┘ │
│                                                              │
│ Asked by   ffsop           ◆ changed since 21 Nov (rebuilt?)   │
│            ~/.local/bin/ffsop · ad hoc · 3f9c…e21a             │
│ Via        Terminal › ffsop     typed at a prompt              │
│ Says       read hitsu-test (Private)       not checked     │
│                                                              │
│ ◆ Changed caller   This is not the ffsop you approved before.  │
│                    Approving trusts this build from now on.  │
│                                                              │
│ Releases your 1Password account password to this program.    │
│ It can read everything, now and for as long as it runs.      │
│                                                              │
│ [ Cancel ]                    Touch ID ready in 1 s …   ( )  │
└──────────────────────────────────────────────────────────────┘
```

The same Full layout, with a known caller and no flags, serves requests whose
stated use is everything (opcli's `plugin init`, ffsop signing out one account of
several).

### Colour, contrast, accessibility

Follows the system appearance; no forced dark mode (opcli forced it). All text
is at least 7:1 on both the panel and the box behind it (computed, sRGB):

| Role | Dark (panel `#1C1C1E`, box `#2A2A2D`) | Light (panel `#FFFFFF`, box `#F2F2F4`) |
|---|---|---|
| Text | `#F5F5F7` 15.6 / 13.1 | `#1D1D1F` 16.8 / 15.1 |
| Secondary | `#C7C7CC` 10.1 / 8.5 | `#48484D` 9.1 / 8.1 |
| Accent (fields) | `#8FD3FF` 10.5 / 8.8 | `#0B4A75` 9.3 / 8.4 |
| Amber | `#FFD479` 12.1 / 10.2 | `#6B4300` 8.7 / 7.7 |
| Red | `#FFB3AB` 10.0 / 8.4 | `#8C1D18` 9.1 / 8.2 |

There is no third, fainter text tier: opcli's `colorTextFaint` was 3.2:1.
Warning boxes use a coloured border on the normal box fill, not a tinted fill,
so these ratios hold. Increase Contrast swaps in pure black/white text.

- **VoiceOver**: the panel is focused (section 3) and read: headline, level
  and scope as one sentence, then flags, then items.
- **Keyboard**: Esc and Cmd-. cancel; so does Ctrl-C in the calling terminal.
  Approval is Touch ID only; there is no button to press.

## 3. Focus

**Default: activate, then give focus back.** In the spike the sensor did
nothing in a non-activating panel, with Cancel the only way out, and worked in
an activated regular app's window. The cause was not isolated, so the helper
uses what worked: it records `NSWorkspace.frontmostApplication`, activates as a
regular app (a Dock icon while the window is up, as opcli does), and shows the
window at floating level, on all Spaces and over full-screen apps. Nothing in
it accepts text. Whether an activated accessory app (`LSUIElement`, no Dock
icon) also works is open question 2.

**When embedded UI is unavailable** (macOS refuses the view, or a future
userPresence key needs the password): use the key with a plain `LAContext` and
let the system dialog appear, with ffsop's current short reason text. This is
today's behaviour.

**Returning.** After any activation the helper reactivates the recorded app
and waits (up to 500 ms) for it to be frontmost again. In every path the
response is written only after the panel is off screen and focus is back, so a
caller that types the moment it has the secret does not race the window.

**hitsu.** The secret is fetched before typing starts, and `hitsu type
--pid` waits up to 30 s for its target to be frontmost, so an activating
prompt delays typing and cannot redirect it. A prompt raised by an unrelated
request while hitsu is typing activates the helper, and hitsu's guard
stops the typing. Both fail safe. The 60 s prompt
timeout is longer than hitsu's 30 s wait: a slow approval makes hitsu give
up, by its own rule.

## 4. Architecture

### Process model

**MVP: one shot.** The caller executes the bundle's binary directly, writes
one request on stdin, reads the result on stdout. The helper is the caller's
child, so the caller's identity and ancestry are there to inspect, and there is
no daemon, socket or state to secure. `open -a` is not used: it reparents the
helper under launchd and loses both stdio and the chain.

Prompts are serialised with a lock file, as shuhi serialises its own: a second
request waits unseen, and its 60 s starts when it is shown.

**Later: agent mode** (phase 3), for session approvals. A LaunchAgent, a Unix
socket in the helper's 0700 directory, peer identified by `LOCAL_PEERTOKEN`.
It holds an unsealed plaintext in locked memory for one scope: (blob, caller
hash, scope process pid + start time, the stated items). It drops it after 10
min unused, at 12 h, and at sleep, screen lock, fast user switch or lid close.
Scope is an ancestor process (the agent, else the terminal tab), never a TTY:
opcli's lesson from 82141f5. A request for anything outside the approved items
prompts again, listing only what is new (a45ae4c). Full requests are never
kept. This gives up "the Secure Enclave decides every time" for the length of
the session; the window must say so on the scope chip and posture line.

### Commands and exit codes

```
inkan key new|list|rm [id]        # prints key id; new never prompts
inkan seal --label L --class master|secret [--key id]   # stdin → blob; never prompts
inkan open                        # stdin: request JSON; stdout: plaintext
```

| Exit | Meaning | `error` on stderr (one JSON line) |
|---|---|---|
| 0 | plaintext on stdout, nothing else | - |
| 1 | helper failed | `internal`, `bad_blob` |
| 2 | malformed request | `bad_request` |
| 3 | nobody approved (matches ffsop and opcli) | `cancelled`, `timeout`, `unavailable` |
| 4 | key gone or invalidated; seal again | `key_invalid` |

### Request

```json
{"v": 1,
 "blob": "<base64>",
 "use": {"verb": "read",
         "service": "1Password",
         "items": [{"account": "my.1password.com", "vault": "Private",
                    "item": "hitsu-test", "field": "password"}],
         "everything": false,
         "for": "hitsu",
         "command": ["task", "deploy"]},
 "scope": "command"}
```

Fixed fields, fixed verbs (`read`, `write`, `sign`, `decrypt`). Every string is
cut to one printable line (no control, bidi or zero-width characters),
middle-truncated at 64 characters; at most 200 items. `use` is optional;
without it the request is Full. Unknown fields are an error, not ignored: an
old helper must not silently drop something a new caller wanted shown.

### Blob

`magic | key id | header length | header JSON | ephemeral public key | AES-GCM`.
The header (`label`, `class`, `sealed_by`, `created`) is in the clear and is
the AEAD's associated data and part of the HKDF info. So the label the window
shows before Touch ID is either the one given at sealing, or decryption fails
and nothing is released. Crypto is otherwise ffsop's (`sep.swift`): P-256 ECDH
in the SEP, HKDF-SHA256, AES-GCM. `class: master` means "this opens other
things", and is what puts "can open every vault" in the posture line.

### Keys

- One helper-owned Secure Enclave P-256 key by default, created on first
  `seal`. Its handle (CryptoKit `dataRepresentation`) and public key are files
  in `~/Library/Application Support/inkan/`, 0600, as ffsop does now. No
  keychain, so no entitlements.
- `[.privateKeyUsage, .biometryCurrentSet]`, as ffsop. No password fallback: it
  is the weaker factor, and its dialog cannot be embedded. A `userPresence`
  key (password, Watch, survives re-enrolment, system dialog only) can be a
  per-key option later if the lid-closed case hurts.
- **Re-enrolment** kills the key. The helper reports `key_invalid` (exit 4)
  and the caller says how to seal again (`ffsop signin`).
- **Rotate**: `key new`, callers reseal on their next write; blobs name their
  key, old keys stay until `key rm`. The helper keeps no list of blobs.
- **Seal** uses the public key only and never prompts. After an unseal the
  helper reseals with the public key the SEP returns, not one read from disk.

### Who is asking

What the helper establishes itself, in the one-shot model:

- its parent's pid, executable path (`proc_pidpath`) and code signature
  (`SecCode` by pid): valid or not, ad hoc or team, code hash;
- whether that hash has been approved before (a small file of hash, path,
  first and last use, count), which drives New/Changed caller;
- the ancestor chain by executable path, shells skipped as ffsop does now.

What it takes on trust and labels as such: `for`, `command`, the items.

What cannot be verified, stated plainly:

- **What the caller does with the plaintext.** ffsop receives the account
  password. "Reads only this item" is ffsop's promise. Only a known, unchanged
  ffsop makes it worth anything, which is why Changed caller is Full.
- **The caller's identity against malware running as the user.** With ad hoc
  signatures there is no identity, only a hash. A hostile parent can fork, exec
  the real ffsop in the parent slot, and have the child run the helper: the
  helper sees ffsop. Simpler still, it can run the real ffsop and read its output;
  then the window is truthful (`Via` shows the odd chain) and the user is the
  check.
- **Interpreters.** `python3 script.py` is python3 to the kernel.
- **The seen-callers file** is writable by the same user.
- **The window's exclusivity.** The key handle is a file any of the user's
  processes can use with a finger on the sensor. Malware does not need the
  helper: it can raise the plain system dialog with any text. The helper's
  window is how honest requests explain themselves; a bare system dialog
  asking for a fingerprint then becomes the anomaly.

A Developer ID changes the last two: see section 5.

## 5. Packaging

- `Inkan.app` in `~/Applications`, built by a Makefile with `swiftc` (no Xcode
  project), signed ad hoc (`LSUIElement` depends on open question 2). Callers execute
  `Inkan.app/Contents/MacOS/inkan` by full path (found via `INKAN` or the
  default location); a two-line `exec` wrapper on PATH for people. It must be
  a bundle so LocalAuthentication and the window have a name and icon.
- **Ad hoc** (now): free, no account. No stable identity, so caller checks are
  hash-pinning only, and no keychain access group, so the key handle is a file.
- **Developer ID** (US$99/year): the key can live in the data-protection
  keychain under an access group, usable only by the helper's signature, which
  closes "malware uses the key directly"; callers get a stable designated
  requirement instead of a hash; the app can be notarised and shared.
- **Self-signed local certificate**: a stable requirement across rebuilds, so
  rebuilding ffsop stops looking like a new caller. No access group.
- Launch: direct exec (MVP); LaunchAgent for agent mode; never `open -a`.
- Minimum macOS 12 (`LAAuthenticationView`); developed and tested on 15.
- Lives in its own repo (`~/ws/inkan`); this document moves there with it.

## 6. Callers

**ffsop.** `unseal(reason)` becomes: build the request from the refs it already
has (`describeRefs` input), `--for`/`FOP_FOR`, and run `inkan open`. `seal()`
runs `inkan seal --class master --label "1Password account password,
<account>"`. Exit 3 passes straight through; exit 4 becomes "run `ffsop signin`".
`requesters()`, `promptReason()` and their tests go: the helper computes the
chain. Until the helper has proved itself, ffsop keeps `sep.swift` behind it as
the fallback when no helper is installed; afterwards `sep.swift`, `libsep.a`
and the Swift link flags go and `sealed_fake.go` fakes the helper call instead.

**Migration.** None in code: `ffsop signout && ffsop signin` after installing the
helper, as with the move off the keychain (735f0fb). Old `se-key` and
`secrets.sealed` are deleted by signout.

**opcli's Secure Enclave mode (the PR, f3e27c3).** Stays self-contained, with
the system dialog: an upstream PR should not depend on a helper that is not
shipped. Offer the helper afterwards as an opt-in (`OPCLI_SEAL_HELPER`). opcli
is signed with a real identity, so upstream could ship the helper with the
keychain-bound key that ad hoc builds cannot have.

**shuhi.** No direct use at first. It passes what it knows down to ffsop:
`FOP_FOR` (in progress), and the command it is about to run (a new
`FOP_COMMAND`, shown as "To run"). Its prefetch already makes one ffsop call per
run, so one window lists the whole batch. `--allow-touchid` and its exit codes
are unchanged. Later shuhi could seal its own cache with `class: secret`.

## 7. Threat model, questions, plan

Defends: an uninformed approval; a habitual tap on an unusual request; a
swapped caller binary (if the user reads the flag); a relabelled blob; a
stolen disk or backup.

### Does not defend

- Malware running as the user (section 4): it can use the key file with a
  system prompt, read a legitimate caller's output, or edit the seen file.
- A caller that lies about its use.
- Root, a compromised window server, or anything that draws over the panel.
- An approved session's plaintext in the agent's memory (phase 3).

### Open questions

1. ~~Does an `LAContext` evaluated through `LAAuthenticationView` satisfy the
   key's `biometryCurrentSet` control with no second system prompt?~~ Yes
   (spike, macOS 15): both `evaluatePolicy` and
   `evaluateAccessControl(.useKeyKeyExchange)` unlock the key with no second
   prompt; the latter binds the approval to the key's own rules and is the
   one to use. Cancel is refused by the Secure Enclave.
2. Does embedded UI work in an accessory app that activates, so there is no
   Dock icon? Untested. The non-activating panel failed under both the accessory
   and the regular policy, so policy alone is not why; activation and key
   status were not varied separately.
3. Is the Developer Program worth it for the keychain-bound key? It is the
   only fix for "any process can use the key file".
4. Should Changed caller be softened by a self-signed identity, or is "you
   rebuilt ffsop, look again" the right cost?
5. Does a stated use of one item deserve Narrow when what is released is a
   master secret? This design says yes for a known caller. The alternative,
   always amber for `class: master`, trains the eye to ignore amber.
6. Is 5 items the right Broad threshold for shuhi's real batches?
7. Is session mode wanted at all? ffsop dropped approvals on purpose (2dbdcba).

### Plan

1. **Spike**: done (branch `ui-spike`). Answered question 1; question 2
   is open.
2. **MVP**: one shot; `key new`, `seal`, `open`; Narrow and Full layouts;
   parent path, signature and chain; exit codes; light and dark; the
   activating fallback with focus return. ffsop uses it when installed.
3. **Trust**: seen-callers file, New/Changed flags, Broad level, arming delay,
   VoiceOver pass, `FOP_COMMAND` from shuhi. ffsop drops `sep.swift`.
4. **Sessions**, only if question 7 says so: LaunchAgent, socket, scopes, lock
   and sleep handling.
5. **Identity**, only if question 3 says so: Developer ID, keychain-bound key,
   designated requirements for callers.

## Name

- **`inkan`** (印鑑): the personal seal you press to approve a document. It
  seals, and it is your mark of consent. Preferred. (`hanko` means the same
  and is taken by a passkey company.)
- **`fuin`** (封印): to seal shut. Short, sits next to `ffsop` and `shuhi`.
- **`nod`**: what it asks you for.
