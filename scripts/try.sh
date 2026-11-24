#!/bin/zsh
# Try Inkan by hand. Raises real Touch ID prompts, on a throwaway key in a temporary
# data directory, sealing a dummy secret: no 1Password, no ffsop, nothing under ~/.ffsop.
#
#   1. builds build/Inkan.app (ad hoc signed)
#   2. makes a key and seals a dummy secret (no prompt)
#   3. opens it, you APPROVE         (flagged new the first time; Touch ID is dim for 1.5 s)
#   4. opens it again               (known now: no flag, Touch ID live at once. APPROVE)
#   5. opens it, you CANCEL          (expects exit status 3)
#   6. opens it, you APPROVE         (checks that focus comes back to the app you started in)
#   7. zsh itself as the caller, twice, you APPROVE both (a shell is never known: flagged both times)
#   8. removes the key, opens again  (expects exit status 4, no prompt)
#
# The caller in steps 3 to 6 is a tiny program compiled here, not zsh: a shell or interpreter
# caller is always Full and never remembered, because what it runs cannot be checked.
#
# Keep this terminal in front when you press Enter: step 6 checks it is in front again afterwards.
set -u; zmodload zsh/datetime
cd "${0:A:h}/.."
make >/dev/null || { echo "build FAILED"; exit 1; }
APP=$PWD/build/Inkan.app/Contents/MacOS/inkan
export INKAN_DIR=$(mktemp -d)/inkan
mkdir -p -m 700 $INKAN_DIR && cp -R ~/Library/Application\ Support/inkan/icons $INKAN_DIR/ 2>/dev/null   # your vault pictures
trap 'rm -rf "${INKAN_DIR:h}"' EXIT
SECRET="dummy-secret-not-from-1password"
# A caller that is not a shell: runs "$@" as its child, stdio and exit status passed through.
cat >${INKAN_DIR:h}/caller.c <<'EOC'
#include <sys/wait.h>
#include <unistd.h>
int main(int argc, char **argv) {
    pid_t p = fork();
    if (p == 0) { execv(argv[1], argv + 1); _exit(127); }
    int st; waitpid(p, &st, 0);
    return WIFEXITED(st) ? WEXITSTATUS(st) : 1;
}
EOC
CALLER=${INKAN_DIR:h}/ffsop
cc -o $CALLER ${INKAN_DIR:h}/caller.c || { echo "cannot compile the caller"; exit 1; }
passes=0; fails=0
pass() { echo "PASS  $1"; passes=$((passes + 1)); }
fail() { echo "FAIL  $1"; fails=$((fails + 1)); }
front() { lsappinfo info -only name "$(lsappinfo front)" | sed -n 's/.*"\(.*\)"$/\1/p'; }
request() { printf '{"v":1,"blob":"%s","use":{"verb":"read","service":"1Password","items":[{"vault":"Infra","item":"hitsu-test","field":"password"}],"for":"hitsu"}}' "$(cat $INKAN_DIR/blob)"; }
# run_open [ENV=VALUE]: sets OUT, RC, SECS, FRONT_AFTER. The caller is $CALLER (DIRECT=1: this shell).
run_open() {
  local s=$EPOCHREALTIME
  if [[ ${DIRECT:-} == 1 ]]; then OUT=$(request | env "$@" $APP open 2>$INKAN_DIR/err); RC=$?
  else OUT=$(request | env "$@" $CALLER $APP open 2>$INKAN_DIR/err); RC=$?; fi
  FRONT_AFTER=$(front); SECS=$(( EPOCHREALTIME - s ))
}
wait_enter() { print -n "\n>> $1 "; read; }

echo ">> Making a key and sealing a dummy secret (no prompt)"
$APP key new >/dev/null && printf '%s' "$SECRET" | $APP seal --label "1Password, my.1password.com" --class master >$INKAN_DIR/blob \
  && pass "key and seal, no prompt" || { fail "key and seal"; exit 1; }

wait_enter "Step 3. Press Enter. 'ffsop ◆ new' in the tree. A countdown stands where the fingerprint goes; when the fingerprint shows, APPROVE."
run_open
[[ $RC == 0 && $OUT == $SECRET ]] && pass "approved: exit 0 and the secret, $(printf '%.1f' $SECS) s with your finger" || { fail "approve: exit $RC"; cat $INKAN_DIR/err; }
echo "      Look for: can you tell who is asking, for what, and where it is?"

wait_enter "Step 4. Press Enter. No 'new' this time: the program is known. Click a +N in the tree to open it. APPROVE."
run_open
[[ $RC == 0 && $OUT == $SECRET ]] && pass "approved again: exit 0" || { fail "second approve: exit $RC"; cat $INKAN_DIR/err; }

wait_enter "Step 5. Press Enter, then CANCEL: click DENY, or press Esc or Cmd-. (keep your finger off the sensor)."
run_open
[[ $RC == 3 && -z $OUT ]] && grep -q '"cancelled"' $INKAN_DIR/err && pass "cancelled: exit 3, nothing printed" || { fail "cancel: exit $RC, wanted 3"; cat $INKAN_DIR/err; }

wait_enter "Step 6. Keep THIS terminal in front. Press Enter, APPROVE, and do not click anywhere else."
BEFORE=$(front)
run_open
[[ $RC == 0 ]] || { fail "focus step: exit $RC"; cat $INKAN_DIR/err; }
[[ $FRONT_AFTER == $BEFORE ]] && pass "focus is back in $BEFORE the moment the secret is printed" || fail "focus: started in '$BEFORE', now in '$FRONT_AFTER'"
echo "      Also check by eye: the window is gone and you can type here at once."

wait_enter "Step 7. zsh itself is the caller now. Press Enter, APPROVE; then again, APPROVE. BOTH must show 'zsh ◆ script' in the tree."
DIRECT=1 run_open; rc1=$RC; DIRECT=1 run_open
[[ $rc1 == 0 && $RC == 0 ]] && pass "zsh as caller: approved twice" || fail "zsh as caller: exits $rc1, $RC"
grep -q '/zsh' $INKAN_DIR/seen.json && fail "zsh was recorded as a known caller" || pass "zsh is not in seen.json"
echo "      Look for: '◆ script' both times. If the second did not show it, FAIL."

echo "\n>> Sealing two vault keys for 'ffsop' alone (no prompt)"
for v in Infra Private; do
  printf "key of $v" | $CALLER $APP seal --label 1Password --class master --service 1Password --account my --vault $v --lock >$INKAN_DIR/blob-$v || fail "seal --lock $v"
done
two() { printf '{"v":1,"blobs":["%s","%s"],"use":{"verb":"read","items":[{"account":"my","vault":"Infra","item":"cloudflare-api","field":"token"},{"account":"my","vault":"Private","item":"hitsu-test","field":"password"}],"for":"hitsu"}}' "$(cat $INKAN_DIR/blob-Infra)" "$(cat $INKAN_DIR/blob-Private)"; }
wait_enter "Step 8. Press Enter. TWO vaults in one window. APPROVE ONCE. A second prompt of any kind is a FAIL."
OUT=$(two | $CALLER $APP open 2>$INKAN_DIR/err); RC=$?
[[ $RC == 0 && $OUT == "[\"$(printf 'key of Infra' | base64)\",\"$(printf 'key of Private' | base64)\"]" ]] && pass "two vault keys" || { fail "two vaults: exit $RC"; cat $INKAN_DIR/err; }
print -n "      Was there exactly one touch, and no other prompt? [y/n] "
REPLY=; until [[ $REPLY == [yn] ]]; do read -k 1; done; echo
[[ $REPLY == y ]] && pass "one touch" || fail "more than one prompt"

echo "\n>> Step 9. Another program asks for the same keys. No window should appear."
OUT=$(two | $APP open 2>$INKAN_DIR/err); RC=$?
[[ $RC == 4 && -z $OUT ]] && grep -q '"wrong_caller"' $INKAN_DIR/err && pass "another program is refused, no window" || { fail "wrong caller: exit $RC, wanted 4"; cat $INKAN_DIR/err; }

echo "\n>> Step 10. Removing the key. No prompt should appear."
$APP key rm "$($APP key list | cut -d' ' -f1)"
run_open
[[ $RC == 4 && -z $OUT ]] && grep -q '"key_invalid"' $INKAN_DIR/err && pass "key gone: exit 4, no window" || { fail "key gone: exit $RC, wanted 4"; cat $INKAN_DIR/err; }

echo "\n$passes passed, $fails failed. The temporary key and data are removed."
(( fails == 0 ))
