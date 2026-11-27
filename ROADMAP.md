# Roadmap

## Known gaps

Handled in code, never tried on hardware:

- **Lid closed, no Touch ID keyboard.** Should say "Touch ID unavailable" and release nothing (exit 3).
- **Touch ID locked after too many failed touches.** Same, until the Mac is unlocked with its password.
- **A fingerprint added or removed.** The key should stop working (exit 4), and the caller has to seal again.
- **VoiceOver on an error.** The error shows for 4 seconds; it may close before it has been read out.
- **A Mac with no Touch ID.** Nothing can be approved. There is no password fallback, by choice.

- **An agent run with its own settings folder is not picked out.** The agent is found only through
  `~/.claude/sessions/<pid>.json`, which such a session does not write, and only for Claude Code. Fix: find the
  agent by its signature, then add the session name where a session file exists. Codex and agy come for free:

  | Harness | Identifier | Team |
  |---|---|---|
  | Claude Code | `com.anthropic.claude-code` | Q6L2SF6YDW |
  | Codex | `codex` | 2DC432GLL2 |
  | agy | `cli` | EQHXZ8M8AV |

  A new harness needs only its row.

Known, and not stopped:

- **Two accounts with a vault of the same name** look the same unless one request names both.
- **A program that asks for something harmless first** is known from then on, if you approve that.
- **Names and icons come from paths and files you can write**: an app in the tree can be imitated, and a session's name edited.
- **A screenshot overlay** or other window raised over the request cancels it.

VoiceOver is not told when the countdown ends and the sensor starts working.

## Ideas

- **Rules per program.** Which program may ask for which vault; asked again when the program changes.
- **A window to choose vaults** at sign-in, for callers such as ffsop.
- **`inkan run`.** Release a sealed value to one command, or ask before running it. First real test: AWS's
  `credential_process`, in front of aws-vault.
- **A log of approvals.**
- **One window for many requests.** Requests waiting at once show as one list with a box beside each; one touch
  approves the ticked ones. A run of writes is then one touch, not a touch each.
- **The agent's reason.** A request may carry a short message from the agent, shown as its word, apart from what
  Inkan checked.
- **YubiKey and other hardware keys**, chosen when a secret is sealed:
  - *either*: Touch ID or the YubiKey. Works with the lid closed, and on a Mac with no Touch ID. As strong as the
    weaker of the two.
  - *instead of* Touch ID.
  - *both*: each holds half; neither opens it alone.

  It has to be a key on the YubiKey that does the opening (PIV key agreement with touch always, or FIDO2
  `hmac-secret`), not a code checked by Inkan. A touch shows that someone is there, not who: it needs the YubiKey's PIN too.
- **A wireless key.** A key on the desk or the keyring that pairs with its own USB dongle over encrypted radio, as
  Logitech's receivers do, not Bluetooth. Nothing like it exists that we know of; daihitsu's hardware is a start.
- **An iPhone app** as another factor, with Face ID. Long term.
- **Crypto wallets**: Inkan as a factor for signing. Long term.
