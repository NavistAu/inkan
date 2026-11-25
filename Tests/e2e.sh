#!/bin/bash
# End to end, through the test build's command line: seal, open, exit codes, the seen file.
# Software key, and INKAN_TEST_UI in place of the window: no Touch ID, nothing on screen.
set -u
BIN=${1:?usage: e2e.sh build/inkan-test}
T=$(mktemp -d)
export INKAN_DIR=$T/data
fails=0
eq() { [ "$2" = "$3" ] || { echo "FAIL  $1: got '$2', want '$3'"; fails=1; }; }
has() { case "$2" in *"$3"*) ;; *) echo "FAIL  $1: '$2' lacks '$3'"; fails=1;; esac; }

# The caller is `inkan-test spawn`, not this shell: a shell caller is never recorded as seen.
# open BLOB UI [extra request JSON in use]: sets OUT, ERR, RC
open_blob() {
  local blob=$1 ui=$2 body=${3:-}
  printf '{"v":1,"blob":"%s","use":{"verb":"read","service":"1Password","items":[{"vault":"Private","item":"hitsu-test","field":"password"}],"for":"hitsu"%s}}' "$blob" "$body" |
    INKAN_TEST_UI=$ui "$BIN" spawn "$BIN" open >"$T/out" 2>"$T/err"
  RC=$?; OUT=$(cat "$T/out"); ERR=$(cat "$T/err")
}
seen_count() { grep -o '"count" : [0-9]*' "$INKAN_DIR/seen.json" 2>/dev/null | head -1 | grep -o '[0-9]*$'; }

ID=$("$BIN" key new); eq "key new prints a key id" "${#ID}" 16
printf 'the secret' | "$BIN" seal --label "Test secret" --class secret >"$T/blob"; eq "seal" $? 0
BLOB=$(cat "$T/blob")

open_blob "$BLOB" approve
eq "open: exit" $RC 0; eq "open: plaintext and nothing else" "$OUT" "the secret"; eq "open: stderr empty" "$ERR" ""
eq "seen after the first unseal" "$(seen_count)" 1
open_blob "$BLOB" approve; eq "seen after the second" "$(seen_count)" 2

# this shell as the direct caller: it works, and is not recorded
printf '{"v":1,"blob":"%s","use":{"verb":"read","items":[{"vault":"P","item":"i"}]}}' "$BLOB" | INKAN_TEST_UI=approve "$BIN" open >"$T/out" 2>/dev/null
eq "a shell as the caller: exit 0" $? 0; eq "a shell as the caller: plaintext" "$(cat "$T/out")" "the secret"
eq "a shell caller is not recorded" "$(seen_count)" 2

open_blob "$BLOB" cancel
eq "cancel: exit 3" $RC 3; eq "cancel: no plaintext" "$OUT" ""; has "cancel: error line" "$ERR" '"error":"cancelled"'
eq "a refusal is not recorded" "$(seen_count)" 2

# a relabelled blob: same length label, so only the AEAD can tell
base64 -D <"$T/blob" | perl -pe 's/Test secret/Best secret/' | base64 >"$T/relabelled"
open_blob "$(tr -d '\n' <"$T/relabelled")" approve
eq "relabelled: exit 1" $RC 1; eq "relabelled: no plaintext" "$OUT" ""; has "relabelled: error" "$ERR" '"error":"bad_blob"'
# truncated
open_blob "$(base64 -D <"$T/blob" | head -c 60 | base64 | tr -d '\n')" approve
eq "truncated: exit 1" $RC 1; has "truncated: error" "$ERR" '"error":"bad_blob"'
eq "failures are not recorded" "$(seen_count)" 2

# malformed requests
open_blob "$BLOB" approve ',"surprise":1'; eq "unknown use field: exit 2" $RC 2; has "unknown use field" "$ERR" '"error":"bad_request"'
echo 'not json' | INKAN_TEST_UI=approve "$BIN" open >/dev/null 2>&1; eq "garbage: exit 2" $? 2
head -c 2200000 /dev/zero | tr '\0' 'a' | INKAN_TEST_UI=approve "$BIN" open >/dev/null 2>&1; eq "oversized stdin: exit 2" $? 2
printf 'x' | "$BIN" seal --label "bad
label" --class secret >/dev/null 2>&1; eq "seal: control character in the label: exit 2" $? 2
printf 'x' | "$BIN" seal --nope >/dev/null 2>&1; eq "seal: unknown option: exit 2" $? 2
"$BIN" bogus >/dev/null 2>&1; eq "unknown command: exit 2" $? 2

# sealed for one program: that program, and no other, not even a copy signed again
printf 'vault key' | "$BIN" spawn "$BIN" seal --label 1Password --class master --service 1Password --account my --vault Private --lock >"$T/locked"; eq "seal --lock" $? 0
LOCKED=$(tr -d '\n' <"$T/locked")
REQ='{"v":1,"blobs":["'$LOCKED'"],"use":{"verb":"read","items":[{"account":"my","vault":"Private","item":"i"}]}}'
echo "$REQ" | INKAN_TEST_UI=approve "$BIN" spawn "$BIN" open >"$T/out" 2>"$T/err"; eq "locked: its program opens it" "$?$(cat "$T/out")" '0["dmF1bHQga2V5"]'
echo "$REQ" | INKAN_TEST_UI=approve "$BIN" open >"$T/out" 2>"$T/err"; eq "locked: a shell is refused" $? 4; has "locked: says so" "$(cat "$T/err")" '"error":"wrong_caller"'; eq "locked: nothing out" "$(cat "$T/out")" ""
cp "$BIN" "$T/other"; codesign --force --sign - --identifier other "$T/other" 2>/dev/null
echo "$REQ" | INKAN_TEST_UI=approve "$T/other" spawn "$BIN" open >"$T/out" 2>"$T/err"; eq "locked: another build is refused" $? 4; eq "locked: nothing out to it" "$(cat "$T/out")" ""
echo "$REQ" | INKAN_TEST_UI=approve "$T/other" swap "$BIN" "$BIN" open >"$T/out" 2>"$T/err"; sleep 1; eq "locked: an impostor that becomes the program gets nothing" "$(cat "$T/out")" ""
echo "$REQ" | sed 's/"vault":"Private"/"vault":"Infra"/' | INKAN_TEST_UI=approve "$BIN" spawn "$BIN" open >"$T/out" 2>"$T/err"; eq "another vault named: exit 2" $? 2
cp "$BIN" "$T/soft"; codesign --force --sign - --identifier inkan-test "$T/soft" 2>/dev/null   # no hardened runtime
printf x | "$T/soft" spawn "$BIN" seal --label L --class master --lock >/dev/null 2>&1; eq "an unprotected program cannot lock to itself" $? 2
printf x | "$BIN" seal --label L --class master --lock >/dev/null 2>&1; eq "a shell cannot lock to itself" $? 2

# a shell refused for a locked blob is refused before the window, whatever the window would have said
echo "$REQ" | INKAN_TEST_UI=cancel "$BIN" open >"$T/out" 2>"$T/err"; eq "locked: refused before any window" $? 4

# a caller that has gone (launchd's child) gets nothing
PLAIN='{"v":1,"blob":"'$BLOB'","use":{"verb":"read","items":[{"vault":"P","item":"i"}]}}'
echo "$PLAIN" >"$T/plain.json"
sh -c '( sleep 0.6; INKAN_TEST_UI=approve exec "$0" open <"$1/plain.json" >"$1/orphan.out" 2>"$1/orphan.err" ) & exit 0' "$BIN" "$T"
sleep 1.8; has "an orphaned caller: cancelled" "$(cat "$T/orphan.err" 2>/dev/null)" '"error":"cancelled"'; eq "an orphaned caller: nothing out" "$(cat "$T/orphan.out" 2>/dev/null)" ""

# the prompt lock: a second request waits for it and goes on when it is free
perl -e 'open(F, ">>", $ARGV[0]) or die; flock(F, 2); sleep 3' "$INKAN_DIR/lock" & HOLD=$!
sleep 0.5
echo "$PLAIN" | INKAN_TEST_UI=approve "$BIN" open >"$T/waited" 2>/dev/null & WAITER=$!
sleep 1.2; eq "a held lock keeps the next request waiting" "$(cat "$T/waited")" ""
wait $HOLD; wait $WAITER; eq "and it goes on once the lock is free" "$(cat "$T/waited")" "the secret"

# a key that is gone is exit 4
"$BIN" key rm "$ID"; eq "key rm" $? 0
open_blob "$BLOB" approve; eq "key gone: exit 4" $RC 4; has "key gone: error" "$ERR" '"error":"key_invalid"'; eq "key gone: no plaintext" "$OUT" ""

[ $fails = 0 ] && echo "PASS  end to end" || exit 1
