# One window for many requests: design

Status: phase 1 is built (the agent, one request to a window), with one change the user decided: requests wait
in the agent's queue until the person asks for a window (see README, "The agent"). Phases 2 to 4 are not built. Written 2026-11-29 against `4c528a0`, on macOS 15.7.7.

From [ROADMAP.md](../../ROADMAP.md): "One window for many requests. Requests waiting at once show as one
list with a box beside each; one touch approves the ticked ones. A run of writes is then one touch, not a
touch each."

The rule it is held to: every Touch ID an agent causes is Inkan's window. The question asked of each choice
below is "is the user going to get an unexpected Touch ID request?"

## The design in brief

1. A long-lived **agent**, `inkan agent`, started at login by launchd and so outside any sandbox, draws every
   window and is the only process that asks for Touch ID.
2. `inkan open` stays the callers' command and does not change for them. It becomes a client: it sends its
   request to the agent over `agent.sock` in the data folder, and waits.
3. The agent establishes who asks by itself: the peer from its audit token (`LOCAL_PEERTOKEN`), which must be
   Inkan's own program, then that peer's parent, checked as `resolveCaller()` checks a parent today.
4. The agent never holds a secret. The client sends each blob without its sealed box; the agent answers with
   one key per blob, which opens that blob and nothing else; the client opens it.
5. Requests that wait together show as one list, grouped by caller, with a ticked box beside each request. One
   touch approves the ticked ones. The others are denied.
6. "Together" means waiting when the window is built, or arriving before its sensor goes live. After that the
   list never grows: a later request gets the next window.
7. Only requests that would be Narrow or Broad alone share a window. A Full request is always alone, as today.
8. A touch approves what was on screen and nothing that comes after: each window has its own `LAContext`,
   invalidated once its keys are made.
9. With no agent, `inkan open` does what it does today: one request, its own window. In a sandbox that fails
   closed, exit 3.
10. ffsop needs no change. For a run of writes to be one touch, shuhi has to send them together; today it
    sends them one at a time, so this is not finished by Inkan alone.

## 1. What this rests on

### Today

`openCommand()` (Open.swift) runs as the caller's child and does everything in one process: `resolveCaller()`,
`parseRequest`, `parseBlob`, `bind`, `refuse`, `KeyStore.load`, `assess`, `panelModel`, `enqueue`,
`acquirePromptLock`, `Prompt.run()`, the `unseal` closure, then `recordSeen`, `appendLog` and `out`. One
request, one window, one `LAContext`. A second request polls `lock` every 100 ms and shows only in the menu.

Prompt.swift says why it is one process: "A Touch ID approval belongs to the process that evaluated it, so the
same process draws the window and does the ECDH with the approved context." A batch has to keep that true
while the blobs belong to several waiting processes.

### Measured in an agent's sandbox

Claude Code runs each Bash command in a Seatbelt sandbox, and `inkan open` inherits it from shuhi or ffsop.
All of this was measured in that sandbox on 2026-11-29, the first row by the coordinator as well.

| A sandboxed child does | Result |
|---|---|
| `LAContext().canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics)` | fails, `NSCocoaErrorDomain` 4099: CoreAuthentication's services cannot be reached |
| `CGSessionCopyCurrentDictionary()` | nil, so `windowServerAvailable()` is false: by the code, `inkan open` exits 3 saying "no window server: this is an SSH session or the screen is locked" |
| `proc_pidpath`, `proc_pidinfo`, `SecCodeCopyGuestWithAttributes` on its parent, inside the same sandbox | work |
| the same on a process outside the sandbox (the agent, the terminal) | refused; only `sysctl` `KERN_PROC_PID` answers, with the parent's pid and start time |
| `connect` to a Unix socket the sandbox lists (`sandbox.network.allowUnixSockets`) | works |
| `connect` to one it does not list; to one that is not there | `EPERM`; `ENOENT` |
| `LOCAL_PEERTOKEN` on an accepted connection | the peer's audit token: pid, pid version, audit session |
| `LOCAL_PEERCRED` from the connecting side | the listener's uid |

So inside a sandbox Inkan can neither ask nor draw, and cannot name anything above the sandbox's edge: no
tree, no agent session. Requests work today only where the run was not sandboxed. A process outside the
sandbox has to do the asking, the drawing and the looking, and a Unix socket is the way to reach it.

### The two callers

- **ffsop** (`~/ws/ffsop`, writes.go). `toolWrite` asks `serve` for a one-time key sealed with `--lock`, then
  runs `inkan open` once for that write: one window per write.
- **shuhi**. `write()` (put.rs) takes shuhi's state lock with `State::open` and holds it across the tool
  call, so across Inkan's window; a run holds it through its whole resolve. A second shuhi waits at shuhi's
  lock, not Inkan's. And an agent usually runs its commands one after another.

So two shuhi requests are almost never waiting at Inkan together. Requests wait at once today only when they
come from callers that are not behind one shuhi state. Section 5 says what a run of writes needs.

## 2. The process model

### The options

| Option | In a sandbox | What crosses between processes | |
|---|---|---|---|
| The `inkan open` that holds `lock` draws the list and opens the others' blobs | Fails whenever that process is sandboxed, which depends on who asked first | plaintext, or a key per blob | No |
| An agent: LaunchAgent, Unix socket, `LOCAL_PEERTOKEN` | Works | plaintext, or a key per blob | **Yes** |
| The approved `LAContext` handed to each waiting process | Useless: the receiver cannot reach CoreAuthentication | a bearer of the whole key | No |
| A key-agreement result for each request | | one key per blob | Not a model alone: it is what the agent answers with |

**The lock holder as host.** It needs no LaunchAgent, and that is all it saves: both ends would still need the
peer checks below. It cannot serve a sandboxed caller, and a sandboxed caller that came first could not host
anyone. The batch would also live in one caller's child: today `tick()` closes the window when
`stillThere(caller)` fails, so a host whose caller left would either break that rule or drop everyone's
request.

**An `LAContext` handed over.** Not with public API: `LAContext.h` in the macOS 15 SDK has no way to move
one. At run time on 15.7.7 the class does answer `externalizedContext` and `initWithExternalizedContext:` and
conforms to `NSSecureCoding`. That is private, for the system's own programs, and was not tried with the key.
If it works it is still the wrong thing to hand over. A context approved for `.useKeyKeyExchange` is good for
any key agreement with the key, so for any blob and not one request, for as long as it lives, to whoever holds
its bytes, with no window. And the sandboxed receiver could not use it.

**A key-agreement result for each request** is taken, as the agent's answer: see "The exchange".

### Chosen: the agent

- `inkan agent`, started by `contrib/au.com.navist.inkan.agent.plist` as the menu is (`RunAtLoad`,
  `KeepAlive`), an accessory app. It binds `agent.sock` in `dataDir()`, mode 0600 in the 0700 folder, and
  holds an `flock` on `agent.lock`: one agent per data folder. `INKAN_DIR` gets its own agent, which
  `scripts/try.sh` and the tests need. A folder whose path does not fit a socket's name (104 bytes) has none.
- The client touches nothing in the data folder but the socket: no key, no `seen.json`, no log, and it
  creates nothing there. A sandbox may forbid all of that. Keys, `seen.json`, `log.jsonl` and `queue/` are
  the agent's.
- It keeps nothing between windows: no plaintext, no key, no approval. This is not the session agent of
  [sealing-helper.md](sealing-helper.md) section 4. "The Secure Enclave decides every time" stays true.
- It takes `lock` while its window is up, as `acquirePromptLock` does. A one-shot window and the agent's are
  then never up together, and `justApproved` and `noteApproved` work across both.
- It is not the menu. `inkan menu` goes on approving nothing and reads `queue/` and `log.jsonl` as now; the
  agent writes them. One process for both would put the menu's reading of provider sockets into the process
  that uses the key.
- A Unix socket, not an XPC Mach service: the sandbox's settings can list a socket, and no such list is
  known for Mach services.
- A new build: the agent accepts only a client that is its own build (below). When the program at its own
  path is no longer the code it runs, it stops accepting, finishes the window it has, and exits; launchd
  starts the new one. A refused client retries for 3 s.

### The exchange

One request per connection, JSON lines as the providers' sockets use. Client and agent are the same build, so
this format is private and can change freely.

```
client → agent   {"open": <the request as on stdin, each blob cut to its head>}
agent → client   {"keys": ["<base64, 32 bytes>", ...]}      one per blob, in order
              or {"error": "cancelled", "detail": "not approved"}      as stderr says today
client → agent   {"opened": true}      or false
```

- A blob's **head** is `magic | key id | header length | header JSON | ephemeral public key`: all of it but
  the AES-GCM box (`ParsedBlob.aad` and `.ephemeral`). The agent has the header to show and check, and the
  ephemeral key to agree with. It never has the box.
- A **key** is what `kek(shared, eph:, pub:, aad:)` in Blob.swift returns: the HKDF of the Secure Enclave's
  shared secret over the ephemeral key, the key's public key and the header. `openBlob` splits in two: the
  agent makes the key, the client does `AES.GCM.open` with it and writes the plaintext to its own stdout.
- The header shown is still the one sealed, or nothing opens: a client that sent another header gets a key
  that does not open its box.
- `opened` is how the agent keeps "a caller is recorded as seen only after a successful unseal": on `true` it
  runs `recordSeen` and logs `approved`; on `false` it logs `failed`.
- Keys are sent only after the window is off screen and focus is back, as the answer is written today.

### Who is asking

1. **The peer is Inkan.** On accept, before reading a byte: `LOCAL_PEERTOKEN`, then
   `SecCodeCopyGuestWithAttributes` with `kSecGuestAttributeAudit`. The code must be valid, have the agent's
   own code hash (`SecCodeCopySelf`), and not be `injectable`. Anything else is closed unread: no row, no
   queue entry, no log line. Only Inkan's client makes "the caller is the peer's parent" true, and only
   Inkan's client is trusted to give the plaintext to that parent's pipe and to nobody else.
2. **The caller is the peer's parent**, found by the agent, never taken from the client. `resolveCaller()`
   takes the child's pid instead of using `getppid()`: `procInfo(client).ppid`, the start time,
   `checkSignature`, `injectable`, `chain(from:)`. `swapped(parent:)` takes the child too and compares the
   client's parent id and exec count with the parent's own. `stillThere` likewise. The agent is not
   sandboxed, so it reads the whole tree, the agent session included.
3. **From the client the agent takes only** the request (the caller's word, labelled as today) and the heads.
4. **`refuse(caller, headers)`** runs on arrival and again at the touch, as it does now. A blob sealed with
   `--lock` gets no row unless the caller meets it.

Can a hostile process join a batch and get another's secret?

- If it is not Inkan's program it is dropped at step 1.
- If it runs Inkan's client, it is a caller like any other: its request shows under its own tree, checked by
  the agent. `--lock` blobs are refused to it. If it is new, changed, a script or unprotected it is Full, and
  a Full request never shares a window (section 4).
- A key goes back only on the connection whose heads made it. If a bug ever crossed two answers, the key
  would open nothing in the wrong client, and the client never passes a key on.

**Pid reuse.** The peer is held by its audit token, which carries the pid version, and by the open
connection. The caller is held by pid, start time and the kernel's unique ids (`swapped`), which are never
reused. `queue/<pid>.json` stays what it is: a label for the menu, which nothing decides by.

**A client or caller dying.** The agent watches each waiting connection and each caller (`stillThere`) on
its timer. A request whose client or caller has gone is marked gone and gets no key. One that goes after its
key is made and before it is sent: the key is dropped.

**The agent dying.** Its clients see the connection close with no answer. Each reconnects once (launchd
restarts the agent) and asks again; failing that it takes the fallback below. A request that was approved
and whose key had not yet been sent is asked for again: the key died with the agent.

### What it exposes

- **Plaintext** never leaves the process the caller started, and is never in the agent. Nor is ciphertext.
- **What leaves the evaluating process** is one 32-byte key per approved blob. It opens that blob and no
  other, but for as long as the blob exists: for a vault key ffsop keeps on disk, until the next
  `ffsop signin`. To whoever also holds the blob it is as good as the plaintext, and gets the same care: it
  is never written to disk or logged, and is held only from the key agreement to the send.
- **What that buys over sending plaintext**: a key that reaches the wrong client is useless there; a
  long-lived process holds no secret value at any time; an answer is 32 bytes whatever the secret's size.
- **The socket** is open to any process of this user. Before the peer check the agent reads nothing. After
  it, one line of at most 256 KiB, parsed as strictly as `parseRequest`.
- **The client does not check the agent**: a sandboxed client cannot (measured: the lookup is refused). It
  checks only that the listener's uid is its own. A program of this user that takes over `agent.sock` can
  deny requests, or draw a look-alike window in their place. It cannot make a key without the Secure
  Enclave's key and a finger. This is the gap README already lists as not stopped: "a program running as you
  that replaces inkan itself, or uses the key's handle with a prompt of its own."
- **Listing `agent.sock` in a sandbox** lets sandboxed commands ask. It does not let them get: the window
  decides. List the socket, not the folder, which also holds `providers/`.

### The one-shot path stays, as the fallback

| `connect` to `agent.sock` | `inkan open` then |
|---|---|
| answers | waits for the agent |
| `ENOENT`, `ECONNREFUSED` | does what `openCommand()` does today: its own window, one request |
| `EPERM` | exit 3 `unavailable`: "this sandbox does not allow Inkan's socket", naming the path to list |
| refused as another build | retries for 3 s, then as `ENOENT` |

Kept because Inkan then still works with nothing installed but the app, `make test` and `scripts/try.sh` need
no launchd, and an agent that is down does not stop work outside a sandbox. It costs little: the one-shot
path is the agent's own code showing a list of one in the caller's child, with `resolveCaller()` on its own
parent. It is today's window with today's checks, so forcing it (by removing the socket) gains nothing. In a
sandbox it fails closed at `windowServerAvailable()`, whose message should then say to start the agent. It
never batches.

### Remote logins

Today a request made over SSH raises no window: `windowServerAvailable()` is false there. An agent in the
console session would happily draw one for a client in an SSH session, which is an unexpected Touch ID
request for whoever is at the Mac. The agent must refuse such a client with `unavailable`. The intended test
is that the peer's audit session, from its token, is the agent's own. Whether that separates a terminal, a
tmux pane and a sandboxed command from an SSH login is not measured: phase 0. The screen-locked half of the
check stays, made by the agent about its own session.

## 3. What "waiting at once" means

The agent keeps the accepted requests in a list, oldest first. That list replaces the polling of `lock`.

**Building a window.** Take the oldest request. Its level is worked out now, with `assess(caller, seen:
Seen.load())` at this moment and not on arrival, so a caller approved a moment ago is known.

- If it is Full, it is shown alone, exactly as today.
- Otherwise it is shown with every other waiting request that is not Full, oldest first, up to the caps. Full
  ones keep their place and come up when they are the oldest.

**Until the sensor is live** the list is open. The window is up and the countdown runs (`narrowDelay` 0.6 s,
or `armDelay` 1.5 s), and Touch ID is not yet evaluating. A request that qualifies and arrives now is added
at the bottom, and the countdown starts again (`clearSince = now`), so every row has been on screen for the
whole delay before any touch counts. This is the gather window, and it costs a lone request nothing. It ends
2 s after the window came up whatever arrives.

**Once the sensor is live** (`startAuth()`) the list is closed. It can lose rows and never gains one.

**After the touch**, a request that arrived in the meantime is in the next window, built when this one is
gone and its keys are sent. `justApproved` holds as now: that window's sensor waits 1.5 s. An approval is
never carried forward. The agent invalidates the `LAContext` as soon as the window's keys are made, on
success too (today only a failure does, because the process exits).

**Caps.**

| | Cap | Why |
|---|---|---|
| Requests in a window | 8 | all visible at once; nothing in a batch scrolls |
| Lines in a window (an item or a vault heading) | 12 | the same; a request with more than 8 of its own is shown alone, scrolling as today |
| Blobs in a window | 32 (`maxBlobs`) | what one request may already ask of one evaluation |
| Requests waiting in the agent | 64 | more are refused at once, `unavailable` |

## 4. The window

A window with one request is today's window, pixel for pixel: no box, the same layout. "The same window
every time; difference means something."

### The list

```swift
struct RequestRow {            // one `inkan open`: approved whole, or not at all
    var verb: String           // its kind: Palette.write(verb) gives the symbol and the colours
    var groups: [Group]        // as today: the place, then its items
    var ticked = true
    var gone = false           // its client or caller left: stays in place, cannot be ticked
}
struct CallerGroup {
    var tree: [TreeRow]        // as today, from tree(_:flag:forName:)
    var level: Level           // narrow or broad: decide() over all its requests' items
    var heading: String?       // "7 secrets", "2 accounts"
    var requests: [RequestRow]
}
struct BatchModel { var callers: [CallerGroup]; var more: Int; var spoken: String }
```

- **Grouped by caller.** Requests whose tree reads the same (`[TreeRow]` is `Equatable`) and whose caller
  has the same code hash are one group. Each group is today's two columns: its tree on the left (`TreeView`,
  folds and all), its requests on the right. Groups stack, a rule between them.
- **A request is a raised box**, as now ("the raised box is what one touch releases"), with a checkbox at its
  left edge. Its rows are today's: the kind's symbol on the kind's fill, the item in bold, what changes in the
  kind's text colour, and for a write the 2 pt outline in that colour. From `Palette.write`: create is a plus
  on green, an edit a pencil on ink, a delete a bin on burnt orange, a move an arrow on teal; a read is the
  key. Requests in one vault share its service and vault lines.
- **The box is per request, not per item.** `inkan open` answers whole or not at all, so exit codes and
  callers do not change, and a move stays one decision.
- **Unticked** is an empty checkbox and a box drawn as an outline with no fill. The text keeps its contrast;
  state is never colour alone. **Gone** is the word "gone" where the checkbox was.
- **Rows never move once the sensor is live.** A gone row stays where it is, so a click cannot land on a
  neighbour.
- **One sensor**, in a column at the right of the list, DENY's label under it as now. Beside it the count,
  "3 of 4", which is what the touch will approve. Under the list, "+2 waiting" when more are queued, so the
  next window is expected.

### Ticking

Everything starts ticked. A click or a key can untick a box and tick it back. It can never add a request, so
nothing but the sensor approves, and the widest the touch can be is what the window first showed.

- **Mouse.** A click anywhere in a request's box toggles it. The first click counts although Inkan is not the
  active app (`acceptsFirstMouse`). Clicks are ignored until the sensor is live: rows may still be
  arriving, and a click already on its way when the window appears must change nothing.
- **Keyboard.** The window comes up without the keyboard and Cmd-Tab reaches it, as now (`joinAppSwitcher`,
  `takeKeyboard`). Then Up and Down move a focus ring between the boxes, Tab also through the folds and DENY,
  and Space toggles the focused box. Esc and Cmd-. deny. Return does nothing.
- **VoiceOver.** Each box is a checkbox whose label is the request as `spoken` words it. The window's first
  sentence says how many requests and callers, then each.
- **The touch** approves the boxes ticked when Touch ID answers. The unticked ones are denied: exit 3. They
  are not kept for another window, which would only ask again for what was just declined.
- **DENY**, Esc and Cmd-. deny every request in the window. A touch with nothing ticked does the same, and no
  key agreement is made.

### Levels

- Each caller group has its own level, from `decide(use:status:blobs:)` over all of its requests' items:
  Narrow, or Broad with its amber heading over that group's boxes. Six single writes from one known caller
  are "6 secrets".
- **A Full request is never in a batch.** Full means "look at this one": the caller is new, changed, a
  script, unprotected or unverified, or it asks for everything. The red word and the 1.5 s are there so that a
  resting finger or a habitual touch does not approve it, and a list invites exactly that touch. It also
  means that to share a window with an expected run, a program must already be one the user approved. The
  cost is one more touch for a request that already costs a look. So "one Full caller among others" does
  not arise: it waits its turn and is shown alone. After ffsop is rebuilt, its first write comes alone and
  says "changed"; once approved, the rest of the run comes together.
- **The sensor's delay** is `armDelay` when the window follows an approval within 3 s (as now) or holds more
  than one caller group, and `narrowDelay` otherwise. Requests from different callers in one window is where
  one could ride on another, so that window always gets the longer look.

## 5. ffsop and shuhi

**ffsop needs no change.** `ffsop tool` runs `inkan open` as now and gets the same answer and exit codes.

- `serve` seals each one-time key with `inkan seal --lock`. `seal` never prompts and stays one shot.
- `tool`'s `inkan open` is now a client. The agent finds the client's parent, which is `ffsop tool`, and
  `meets(caller, requires)` holds for it as it does today.
- Several `ffsop tool` at once are several connections to `serve` (it already serves each in its own
  goroutine) and several requests at the agent: one window, one box per write, a move one box of two rows.
- A write whose box is unticked: `tool` gets exit 3 and says 77 "not approved"; `serve` forgets its key when
  the connection closes. The others are written.
- In a sandbox, `ffsop tool` needs two sockets listed: Inkan's `agent.sock` and ffsop's own `serve.sock`.

**A run of writes is one touch only if the writes wait together.** Inkan alone cannot make requests that
come one after another into one touch without approving something not yet on screen, which point 8 refuses.
So the run has to arrive together, and that is shuhi's to do:

- several refs in one `shuhi put` (or `del`), which starts the `ffsop tool` calls together and reports each
  result, a denied one included; or
- not holding its state lock while a tool waits for the touch, so that two shuhi commands can wait together.

The first is what helps an agent, which runs one command at a time. Neither is designed here.

## 6. Failure and abuse

| Case | What happens |
|---|---|
| One request unticked, the others approved | Its client gets `cancelled`, exit 3, logged `denied`. The others get their keys. Neither affects the other. |
| A touch while another program's window covers ours (`covered()`) | As today: nothing is approved; every request exits 3. |
| A client or caller goes while shown | Its row is marked gone, in place. If none are left the window closes. |
| A caller that exec'd, or no longer meets `--lock`, at the touch | That request alone fails: `cancelled` or `wrong_caller`. |
| A key removed or fingerprints changed while shown | The key agreement fails for the rows of that key: the error state as today, `key_invalid` for them. The other rows' keys go out when the window closes. |
| A blob that was altered | The client's AES-GCM fails: exit 1 `bad_blob`, `opened: false`, logged `failed`, the caller not recorded. The window's "Stored data was altered" is lost: the agent cannot know while the window is up. |
| A request that changes while shown | It cannot. The client sends it once; more bytes before the answer close the connection. What the window shows and what the key is made from are the agent's one copy. Status and session name are read when the window is built. |
| A request arriving while shown | Joins before the sensor is live; waits after. |
| A flood | 64 waiting, 8 to a window, 1.5 s before each window after an approval. Peers that are not Inkan cost one signature check each. A program that asks again after each denial brings the next window, as it does today. |
| A program the user once approved asks beside a run | Its own group under its own tree, ticked, and the window waits 1.5 s. This is the feature's residual risk: one touch covers several things, and each has to be read. |
| The screen locks | As today: `unavailable`. |

**The log.** One line per request, as now, written by the agent: `LogEntry` and its outcomes do not change,
and an unticked request is `denied`. `queue/<client pid>.json` is written by the agent when a request is
accepted and removed when it is answered, so the menu's Waiting list reads as now. Names and outcomes only:
never a key. Not recorded: which requests shared a touch.

## 7. Plan

Each phase is usable and safe alone. `make test` stays free of Touch ID: the test build's `INKAN_TEST_UI`
stands in for the window, extended to say which rows to untick and to write down what each window showed.

### Phase 0: a spike, by hand, on hardware

Throwaway code, as `ui-spike` was. The design stands on these, and none can be tested without a finger.

1. An accessory app started by launchd shows the window and the sensor works. Then a second and a third
   window in the same process, each with a new `LAContext` and `LAAuthenticationView`, with the activation
   policy going to `.regular` and back to `.accessory` (today the process ends at `.prohibited`).
2. One evaluation covers 32 key agreements with no second prompt.
3. Focus returns to the app that had it, and Cmd-Tab reaches the window, when the asker is the agent.
4. The audit session of a peer from a terminal, a tmux pane, a sandboxed Claude Code command and an SSH
   login: which equal the agent's.
5. A sandboxed command with `agent.sock` listed gets a window and its secret.

If 1 fails for repeated windows, the agent starts a child for each window (`inkan window`, today's one-shot
shape, outside the sandbox because the agent is), and keys cross one more pipe between two Inkan processes.

### Phase 0 results (2026-11-29, by hand)

Log: `spike/agent/results-2026-11-29.log`.

1. **Yes.** One accessory process started by launchd showed three windows in turn, each with a new `LAContext`
   and `LAAuthenticationView`, switching to `.regular` and back; the sensor worked every time.
2. **Yes.** One touch covered 32 key agreements, in about 350 ms.
3. **Yes**, focus went back to the app that had it each time. Cmd-Tab reached the waiting window; on the first
   window the window did not become key, on later ones it did. The real agent must make the window key on
   activation (as `takeKeyboard()` does) and not rely on AppKit to.
4. **Yes.** A Claude Code session and a zsh in a tmux pane both share the agent's audit session (100018),
   with flags `graphic-access, tty, console-access, authenticated`. A peer over `ssh localhost` has its own
   session (113834) with flags `tty, REMOTE, authenticated`: no console access. The agent refuses a peer whose
   session differs from its own, or whose flags lack console access or say remote.
5. **Yes.** A `sandbox-exec` client that lists the socket got its window and its secret; one that does not list
   it is refused with EPERM before reaching the agent.

Two findings that change the build:

- **An invalidated `LAContext` still opens keys.** After `invalidate()`, a key agreement with the same key
  reference still succeeded. Design point 8 cannot rest on `invalidate()`: the agent drops the `SecKey`
  reference made under that context and makes a new one for each window, and the check is repeated against that.
- **A client that leaves kills the agent with SIGPIPE.** The first agent died (exit -13) writing an answer to a
  client that had gone. The agent ignores SIGPIPE and treats EPIPE as the client gone.

### Phase 1: the agent, one request to a window

The smallest step. Useful: sandboxed callers work. Safe: the window and its rules do not change.

Built: `inkan agent`; `inkan open` as client with the fallback; the caller found from the peer; heads and
keys; the agent's list in place of polling `lock`; the plist; README's sandbox line.

Tests:

- selftest: `resolveCaller` given a child agrees with what that child resolves for itself; `swapped` for a
  pair; a head parses and a truncated one does not; making a key then opening equals `openBlob`; the key of
  blob A does not open blob B.
- e2e, with `inkan-test agent` in a temporary `INKAN_DIR`: the whole of today's `Tests/e2e.sh` passes
  through the agent, and again with no agent (the fallback). A program that is not Inkan speaks the protocol
  to the socket: closed unread, no queue entry, no log line. A client of another build: refused, falls back.
  `swap`'s impostor gets nothing. The agent killed while a request waits: the client asks again and is
  answered. No key or secret in `log.jsonl` or `queue/`.
- By hand (`scripts/try.sh`): its steps through the agent; one from a sandboxed command; one over SSH, which
  must raise no window.
- `make fuzz` on the socket's line parser. `make mutate` over the peer and caller checks.

### Phase 2: the list

Built: `BatchModel` and its layout; ticking; the selection rules of section 3 for what is already waiting.
The list is fixed when the window is built.

Tests:

- selftest: selection (oldest first, Full alone, caps); grouping by tree; a group's level from all its items
  (five narrow singles and one more is Broad, "6 secrets"); the delay with two caller groups; with a counting
  `Agreer`, the key agreements made are exactly those of the ticked, live rows.
- e2e: three clients held waiting, each with its own secret, then one window: each gets its own secret and
  no other; one unticked exits 3 and is logged `denied`; one killed while waiting, the others still answered;
  a shell among known callers gets a window of its own.
- `make render`: batch layouts (two callers, eight requests, each kind of write, unticked, gone; light, dark
  and Increase Contrast). The single-request renders are byte for byte what they were.
- By hand: three callers waiting; untick one by mouse and one by keyboard after Cmd-Tab; the denied ones exit
  3; focus returns.

### Phase 3: gathering before the sensor is live

Built: rows added during the countdown, the restart, the 2 s limit.

Tests: selftest of the states with a clock passed in (an arrival before live joins and restarts the countdown;
after live it waits; nothing joins after 2 s). e2e: five clients started together, one window. By hand: five
at once from a script, watching the rows land before the sensor shows. If relaying the panel around the
`LAAuthenticationView` misbehaves on hardware, hold the window back 250 ms instead and show it complete.

### Phase 4: the callers

Not this repository. shuhi sends a run together (section 5); shuhi's and ffsop's docs name the sockets to
list for a sandbox. Test: a run of five writes through shuhi is one window and one touch.

## 8. Not decided

- **Whether one process can show window after window with a working sensor.** Hardware only: phase 0.
  Everything else in the agent is ordinary.
- **How the agent tells a remote login.** The audit session is the candidate and is not measured. Without an
  answer the agent must not ship: it would turn an SSH request into a window.
- **Whether the fallback stays for good.** Recommended now. Once the agent has run for a while, dropping it
  leaves one path and loses use without install.
- **Callers mixed in one window.** Chosen, with the 1.5 s delay, because the roadmap asks for one list. One
  caller to a window is the stricter rule and costs a touch per caller. It is the user's risk to weigh.
- **Unticked means denied.** Chosen. "Left waiting" is the other reading, and one line to change.
- **The caps** (8 requests, 12 lines) are guesses until `make render` and real runs.
- **How shuhi sends a run together**: shuhi's design. Until it does, the list helps only callers that
  already wait at once.
- **Whether the log says which requests shared a touch.** Left out. Useful when reading back what one touch
  approved; a new field in `LogEntry`.
- **Whether a box ticked back should count only after a delay.** Left out: a program that can forge clicks
  is with "anything that draws over the panel", which Inkan does not defend against.
