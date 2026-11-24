# inkan

A small macOS app that seals and unseals data with a Secure Enclave key, and asks
for Touch ID in its own window: one that says what is released, to whom, for what.
Design: [docs/design/sealing-helper.md](docs/design/sealing-helper.md).

```
inkan key new|list|rm [id]                                # key new never prompts
inkan seal --label L --class master|secret [--key id]     # stdin -> blob (base64); never prompts
inkan open                                                # stdin: request JSON; stdout: plaintext
```

Exit: 0 ok; 1 helper failed (`internal`, `bad_blob`); 2 malformed request (`bad_request`);
3 nobody approved (`cancelled`, `timeout`, `unavailable`); 4 key gone (`key_invalid`).
The error is one JSON line on stderr.

## Build

```
make             # build/Inkan.app, ad hoc signed; callers run Inkan.app/Contents/MacOS/inkan
make test        # software key, no Touch ID, nothing on screen
make render      # build/render/*.png: every layout, light and dark
scripts/try.sh   # by hand, with Touch ID, on a throwaway key (see the top of the script)
```

Needs the Xcode Command Line Tools. No Xcode project, no dependencies, macOS 12 or later.

## Data

`~/Library/Application Support/inkan/` (`INKAN_DIR` moves it): `keys/<id>.key` (the key's
handle, useless off this Mac), `keys/default`, `seen.json` (callers that have had a secret
released) and `lock`. The app is an accessory app (`LSUIElement`): no Dock icon.

## The window

Left, the process tree as a line with app icons, naming the agent; unimportant programs fold.
Right, the service, the vault in it and the item in that, with the sensor on it. DENY below.
A vault's picture is `~/Library/Application Support/inkan/icons/<service>/<vault>.png`, if there. inkan never
fetches one.

## Levels

- **Narrow**: a caller approved before, at most 5 items, one account.
- **Broad**: a known caller and more than 5 items, or several accounts. Said in amber over the items.
- **Full**: the stated use is everything or missing, or the caller is new, changed, unsigned
  or could not be checked. Said beside the caller, and Touch ID is not evaluating for the first 1.5 s.

A caller is recorded as seen only after a successful unseal.

A shell or interpreter as the direct caller (zsh, bash, python3.12, Python, node, perl, ruby ...)
is always Full and never recorded: the kernel shows only the interpreter, so one approval would
make every later script look known. It is matched by the resolved executable's name,
case-insensitively and without version suffix. Remaining limit: a renamed or copied interpreter
is not recognised, and is treated like any other program.
