# inkan

A small macOS app that seals and unseals data with a Secure Enclave key, and asks
for Touch ID in its own window: one that says what is released, to whom, for what.
Design: [docs/design/sealing-helper.md](docs/design/sealing-helper.md). Known gaps: [ROADMAP.md](ROADMAP.md).

```
inkan key new|list|rm [id]                                # key new never prompts
inkan seal --label L --class master|secret [--key id]     # stdin -> blob (base64); never prompts
           [--service S --account A --vault V] [--lock]
inkan open                                                # stdin: request JSON; stdout: plaintext
inkan agent                                               # the LaunchAgent that asks for Touch ID (below)
inkan menu                                                # the menu bar (below)
```

Exit: 0 ok; 1 helper failed (`internal`, `bad_blob`); 2 malformed request (`bad_request`);
3 nobody approved (`cancelled`, `timeout`, `unavailable`); 4 key gone (`key_invalid`) or
not the program it was sealed for (`wrong_caller`).
The error is one JSON line on stderr.

A request waits for you with no time limit; a caller that goes takes its request with it. With the agent
running, a request waits in its queue until you ask for its window (below). The window comes up without
taking the keyboard unless you asked for it; then Esc denies. Only the sensor approves.

## Build

```
make             # build/Inkan.app, ad hoc signed; callers run Inkan.app/Contents/MacOS/inkan
make test        # software key, no Touch ID, nothing on screen
make render      # build/render/*.png: every layout, light and dark
make fuzz        # seeded fuzzer on the test build: FUZZ=60 SEED=7; a failure prints its seed and input
make mutate      # breaks a copy of the decision code one way at a time; lists what the tests miss (about 30 min)
make icon        # redraws Resources/Inkan.icns from scripts/icon.py (needs uv); previews in build/icon-preview/
scripts/try.sh   # by hand, with Touch ID, on a throwaway key (see the top of the script)
```

Needs the Xcode Command Line Tools. No Xcode project, no dependencies, macOS 12 or later.

## What a seal can tie down

- `--service --account --vault`: where the secret belongs. `open` then refuses a use that names
  any other vault, so the vault in the window is the sealed one, not the caller's word. The item
  still is.
- `--lock`: only the program that sealed it may open it; any other is refused, with no window.
  It is tied to the caller's designated requirement: for an ad hoc signature, that exact build.
  A caller that exec'd after starting inkan is refused too, as it may have become the program.
  The caller needs the hardened runtime, with no entitlement that lets other code in
  (`get-task-allow`, `allow-dyld-environment-variables`, `disable-library-validation`).

`open` takes `blob`, or `blobs` (several, under one touch; the answer is a JSON array of base64).

Not stopped: a program running as you that replaces inkan itself, or uses the key's handle with a
prompt of its own. It still needs your finger.

## Data

`~/Library/Application Support/inkan/` (`INKAN_DIR` moves it): `keys/<id>.key` (the key's
handle, useless off this Mac), `keys/default`, `seen.json` (callers that have had a secret
released) and `lock`. The app is an accessory app (`LSUIElement`): no Dock icon.
Also `log.jsonl` (each request a window showed, and its outcome: names only, never a value; the last 500 kept),
`queue/` (requests waiting for their window, written by the agent or by a one-shot `inkan open`: names only), `config.json` (the menu's settings),
`providers/` (sockets of services that use Inkan), and the agent's `agent.sock` and `agent.lock` (one agent to a folder; `INKAN_DIR` gets its own).

## The agent

`inkan agent`, started at login by `contrib/au.com.navist.inkan.agent.plist`, is the one process that asks for
Touch ID, and so it works for callers in a sandbox. It listens on `agent.sock` in the data folder (made 0700,
the socket 0600). `inkan open` does not change for its callers: with the agent running it is the agent's client;
with none (the socket is not there, or no one listens) it shows its own window as before.

- **Who asks** is found by the agent, not taken from the client: the client must be this very build of Inkan, with
  nothing put into it, known by its audit token; the caller is that client's parent, checked as before. A client
  from another login session (an SSH login), or a session that is remote or has no console, is refused: exit 3,
  `unavailable`. Another build of Inkan as the client is closed unread; it tries again for 3 s, then shows its own window.
- **The agent never holds a secret.** The client sends each blob without its sealed box; the agent answers with the
  32-byte key that opens that blob and no other, and the client opens it. Each window has its own Touch ID context
  and its own key references, both dropped when it ends.
- **The queue first.** By default a request opens no window when it arrives. It waits in the agent's queue, and the
  menu bar shows the count. Its window opens when you ask: the shortcut, a click on Inkan in the menu bar (right- or
  Control-click for the menu), or on the request in the menu's Waiting list. It opens the oldest, with the keyboard;
  once it ends, the next one opens, until the queue is empty. A request that arrives later waits for the next ask.
  Settings can show each window at once instead.
- **In a sandbox**, list the socket (not the folder) for `inkan open` to reach it. For Claude Code, in
  `sandbox.network.allowUnixSockets`: `~/Library/Application Support/inkan/agent.sock`. A sandbox that does not
  list it makes `inkan open` exit 3, `unavailable`, naming the path to list. Listing it lets a sandboxed command ask;
  the window still decides.

## The menu

`inkan menu`, started at login (`contrib/au.com.navist.inkan.menu.plist`), puts Inkan in the menu bar: what
is waiting (the icon turns orange, with the count beside it), what each service says of itself, and the last
requests. It approves nothing; it asks the agent for a window. A service lists itself with a socket in `providers/` that answers
`{"req":{"op":"status"}}` with one line, `{"out":"<a few words>"}`.

**Settings…** (⌘,) in the menu opens Inkan's Settings window, saved to `config.json` as you change it:

- **Shortcut**: a key of your choice (none by default) that brings the waiting window forward from any app
  with the keyboard, so Esc denies and the sensor approves. Click the field and press the keys; Esc cancels,
  the (x) clears. The key itself never approves.
- **When a request arrives**: wait in the agent's queue until you ask (the default; with no agent, as the next
  choice); or show the window at once: in the background, one ⌘Tab away; forward, with the keyboard; or in the
  background out of ⌘Tab, reached by the shortcut only. With VoiceOver on, the window always takes the keyboard, so
  VoiceOver can read the request. It applies to the next window.

## The window

Left, the process tree as a line with app icons, naming the agent; unimportant programs fold.
Right, the service, the vault in it and the item in that, with the sensor on it. DENY below.
A vault's picture is `~/Library/Application Support/inkan/icons/<service>/<vault>.png`, if there. inkan never
fetches one.

## Levels

- **Narrow**: a caller approved before, at most 5 items, one account.
- **Broad**: a known caller and more than 5 items, or several accounts. Said in amber over the items.
- **Full**: the stated use is everything or missing, or the caller is new, changed, unsigned,
  unprotected (other code can be put into it) or could not be checked. Said beside the caller, and Touch ID is not evaluating for the first 1.5 s, nor
  for the first 1.5 s of any window within 3 s of an approval.

A caller is recorded as seen only after a successful unseal.

A shell or interpreter as the direct caller (zsh, bash, python3.12, Python, node, perl, ruby ...)
is always Full and never recorded, and so is a program that runs what it is told to (make, find, git,
ssh, uv ...) or is unprotected: the kernel shows only the interpreter, so one approval would
make every later script look known. It is matched by the resolved executable's name,
case-insensitively and without version suffix. Remaining limit: a renamed or copied interpreter
is not recognised, and is treated like any other program.
