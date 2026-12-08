package main

import (
	"context"
	"encoding/json"
	"errors"
	"io"
	"net"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"testing"
	"time"

	op "github.com/1password/onepassword-sdk-go"
)

type fakeWriter struct {
	got     []writeReq
	value   []byte
	values  []string // every value written, in order
	checked []string // vaults serve asked about before the window
	missing string   // a vault 1Password does not have
	exists  string   // the items 1Password has, comma-separated
	broken  string   // an item whose write fails
}

func (f *fakeWriter) write(r writeReq, v []byte) (string, error) {
	if r.Op == "check" {
		f.checked = append(f.checked, r.Vault)
		if r.Vault == f.missing {
			return "", werr(4, "no vault %q", r.Vault)
		}
		if r.Item != "" && !slices.Contains(strings.Split(f.exists, ","), r.Item) {
			return "absent", nil
		}
		return "exists", nil
	}
	if f.broken != "" && r.Item == f.broken {
		return "", werr(5, "1Password: it broke")
	}
	f.got, f.value = append(f.got, r), v
	f.values = append(f.values, string(v))
	return "updated 2", nil
}

func fakeInkan(t *testing.T) string {
	p, err := filepath.Abs("testdata/fake-inkan")
	if err != nil {
		t.Fatal(err)
	}
	return p
}

// pair runs handleWrite on one end of a socket pair and returns the other.
func pair(t *testing.T, w writer) net.Conn {
	a, b := net.Pipe()
	go handleWrite(a, server{helper: fakeInkan(t), account: "my", writer: func() (writer, error) { return w, nil }, trusted: true}, time.Now)
	t.Cleanup(func() { b.Close() })
	return b
}

func TestAWriteIsMadeOnlyAfterInkanOpensItsKey(t *testing.T) {
	log := filepath.Join(t.TempDir(), "log")
	t.Setenv("FAKE_INKAN_LOG", log)
	w := &fakeWriter{exists: "github"}
	out, err := toolWrite(pair(t, w), fakeInkan(t), writeReq{Op: "put", Vault: "Private", Item: "github", Field: "password"}, []byte("s3cret"))
	if err != nil || out != "updated 2" || len(w.got) != 1 || string(w.value) != "s3cret" {
		t.Fatalf("out %q err %v got %+v", out, err, w.got)
	}
	b, _ := os.ReadFile(log)
	lines := strings.Split(strings.TrimSpace(string(b)), "\n")
	if len(lines) != 2 || !strings.HasPrefix(lines[0], "seal ") || !strings.Contains(lines[0], "--vault Private") || !strings.Contains(lines[0], "--lock") {
		t.Fatalf("Inkan was asked %q", lines)
	}
	var req inkanRequest
	if err := json.Unmarshal([]byte(strings.TrimPrefix(lines[1], "open ")), &req); err != nil {
		t.Fatal(err)
	}
	if req.Use.Verb != "write" || len(req.Use.Items) != 1 || req.Use.Items[0] != (inkanItem{Account: "my", Vault: "Private", Item: "github", Field: "set password"}) {
		t.Fatalf("the window would show %+v", req.Use)
	}
	if strings.Contains(string(b), "s3cret") {
		t.Fatal("the value reached Inkan")
	}
}

func TestAMissingVaultFailsBeforeAnyWindow(t *testing.T) {
	log := filepath.Join(t.TempDir(), "log")
	t.Setenv("FAKE_INKAN_LOG", log)
	w := &fakeWriter{missing: "Private"}
	r := writeReq{Op: "mv", Vault: "Infra", Item: "github", To: "Private"}
	_, err := toolWrite(pair(t, w), fakeInkan(t), r, nil)
	var we *writeErr
	if !errors.As(err, &we) || we.Code != 4 || len(w.got) != 0 || len(w.checked) != 2 {
		t.Fatalf("err %v, wrote %+v, checked %v", err, w.got, w.checked)
	}
	if b, _ := os.ReadFile(log); len(b) != 0 {
		t.Fatalf("Inkan was asked %s", b)
	}
}

func TestNothingIsWrittenWithoutTheTouch(t *testing.T) {
	t.Setenv("FAKE_INKAN_EXIT", "3")
	w := &fakeWriter{}
	_, err := toolWrite(pair(t, w), fakeInkan(t), writeReq{Op: "del", Vault: "V", Item: "i"}, nil)
	var we *writeErr
	if !errors.As(err, &we) || we.Code != 77 || len(w.got) != 0 {
		t.Fatalf("err %v, wrote %+v", err, w.got)
	}
}

// A caller that talks to the socket itself, and has no key, or another key.
func TestAWrongKeyWritesNothing(t *testing.T) {
	w := &fakeWriter{}
	c := pair(t, w)
	enc, dec := json.NewEncoder(c), json.NewDecoder(c)
	_ = enc.Encode(toolMsg{Req: &writeReq{Op: "put", Vault: "V", Item: "i", Field: "f"}})
	var m serveMsg
	if err := dec.Decode(&m); err != nil || len(m.Blobs) != 1 {
		t.Fatalf("%v %+v", err, m)
	}
	_ = enc.Encode(toolMsg{Keys: []string{"AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA="}, Value: []byte("x")})
	m = serveMsg{}
	_ = dec.Decode(&m)
	if m.Code != 77 || len(w.got) != 0 {
		t.Fatalf("%+v, wrote %+v", m, w.got)
	}
}

func TestAMoveShowsAndSealsBothVaults(t *testing.T) {
	log := filepath.Join(t.TempDir(), "log")
	t.Setenv("FAKE_INKAN_LOG", log)
	w := &fakeWriter{}
	r := writeReq{Op: "mv", Vault: "Infra", Item: "github", To: "Private"}
	if _, err := toolWrite(pair(t, w), fakeInkan(t), r, nil); err != nil {
		t.Fatal(err)
	}
	b, _ := os.ReadFile(log)
	if strings.Count(string(b), "seal ") != 2 || !strings.Contains(string(b), "--vault Infra") || !strings.Contains(string(b), "--vault Private") ||
		!strings.Contains(string(b), `"field":"move to Private"`) || !strings.Contains(string(b), `"field":"move here from Infra"`) {
		t.Fatalf("Inkan was asked %s", b)
	}
}

// `inkan-op connect`: one window opens every vault key and serve's key, and says what 1Password does next.
// 1Password's own dialog (serve's connect) never comes unless that window announced it.
func TestSigninIsOneTouchAndAnnouncesOnePasswordsDialog(t *testing.T) {
	log := filepath.Join(t.TempDir(), "log")
	t.Setenv("FAKE_INKAN_LOG", log)
	dialogs := 0
	alive := []bool{false} // what serve finds each time it asks 1Password; the last holds
	signin := func() (string, error) {
		a, b := net.Pipe()
		s := server{helper: fakeInkan(t), account: "Personal", trusted: true, connect: func() error { dialogs++; return nil }}
		s.alive = func() bool {
			now := alive[0]
			if len(alive) > 1 {
				alive = alive[1:]
			}
			return now
		}
		go handleWrite(a, s, time.Now)
		return toolSignin(b, fakeInkan(t), "my", []sealedVault{{Name: "Infra", Blob: "fake:aW5mcmE="}, {Name: "Private", Blob: "fake:cHJpdg=="}})
	}
	window := func() inkanRequest {
		t.Helper()
		b, _ := os.ReadFile(log)
		_ = os.Remove(log)
		lines := strings.Split(strings.TrimSpace(string(b)), "\n")
		if len(lines) != 2 || lines[0] != "seal --class secret --label inkan-op write --lock --service 1Password --account my --vault "+connectVault {
			t.Fatalf("Inkan was asked %q", lines)
		}
		var req inkanRequest
		if err := json.Unmarshal([]byte(strings.TrimPrefix(lines[1], "open ")), &req); err != nil {
			t.Fatal(err)
		}
		return req
	}

	out, err := signin()
	if err != nil || out != "connected" || dialogs != 1 {
		t.Fatalf("%q %v, %d dialogs", out, err, dialogs)
	}
	req := window()
	want := []inkanItem{
		{Account: "my", Vault: "Infra", Item: "inkan-op may read here", Field: "each read asks again, in Inkan"},
		{Account: "my", Vault: "Private", Item: "inkan-op may read here", Field: "each read asks again, in Inkan"},
		{Account: "my", Vault: connectVault, Item: "Next: 1Password's own Touch ID dialog", Field: "1Password's rule before inkan-op may write to Personal"},
		{Account: "my", Vault: connectVault, Item: "inkan-op may write to all of Personal", Field: "until 1Password locks; each write asks again, in Inkan"},
	}
	if len(req.Blobs) != 3 || req.Use.Verb != "write" || !slices.Equal(req.Use.Items, want) {
		t.Fatalf("the window would show %+v, for %d keys", req.Use, len(req.Blobs))
	}
	for _, it := range req.Use.Items {
		if len(it.Item) > 64 || len(it.Field) > 64 {
			t.Errorf("Inkan would cut %+v", it)
		}
	}

	alive = []bool{true} // still connected: the window says no dialog comes, and none does
	if _, err := signin(); err != nil || dialogs != 1 {
		t.Fatalf("%v, %d dialogs", err, dialogs)
	}
	if it := window().Use.Items[2]; it.Item != "No 1Password dialog this time" {
		t.Fatalf("the window would show %+v", it)
	}

	alive = []bool{true, false} // locked while the window was up: a dialog now would be one nobody announced
	var we *writeErr
	if _, err := signin(); !errors.As(err, &we) || we.Code != 5 || !strings.Contains(we.Msg, "inkan-op connect") || dialogs != 1 {
		t.Fatalf("%v, %d dialogs", err, dialogs)
	}

	alive = []bool{false}
	t.Setenv("FAKE_INKAN_EXIT", "3")
	if _, err := signin(); !errors.Is(err, ErrAuthRefused) || dialogs != 1 {
		t.Fatalf("without the touch: %v, %d dialogs", err, dialogs)
	}
	t.Setenv("FAKE_INKAN_EXIT", "4")
	if _, err := signin(); !errors.Is(err, errSealedElsewhere) || dialogs != 1 {
		t.Fatalf("keys of another build: %v, %d dialogs", err, dialogs)
	}
}

func TestAnyoneMayAskOnlyForStatus(t *testing.T) {
	log := filepath.Join(t.TempDir(), "log")
	t.Setenv("FAKE_INKAN_LOG", log)
	ask := func(r writeReq, connected bool) serveMsg {
		a, b := net.Pipe()
		defer b.Close()
		w := func() (writer, error) {
			if connected {
				return &fakeWriter{}, nil
			}
			return nil, werr(5, "not connected")
		}
		go handleWrite(a, server{helper: fakeInkan(t), account: "my", writer: w}, time.Now)
		_ = json.NewEncoder(b).Encode(toolMsg{Req: &r})
		var m serveMsg
		_ = json.NewDecoder(b).Decode(&m)
		return m
	}
	if m := ask(writeReq{Op: "status"}, true); m.Out != "connected" {
		t.Fatalf("%+v", m)
	}
	if m := ask(writeReq{Op: "status"}, false); m.Out != "not connected: run 'inkan-op connect'" {
		t.Fatalf("%+v", m)
	}
	if m := ask(writeReq{Op: "put", Vault: "V", Item: "i", Field: "f"}, true); m.Code != 4 || len(m.Blobs) != 0 {
		t.Fatalf("another program got %+v", m)
	}
	if m := ask(writeReq{Op: "connect", Account: "my"}, false); m.Code != 4 {
		t.Fatalf("another program connected: %+v", m)
	}
	if _, err := os.Stat(log); err == nil {
		t.Fatal("another program reached Inkan")
	}
}

func TestListingNamesTakesAReadTouch(t *testing.T) {
	log := filepath.Join(t.TempDir(), "log")
	t.Setenv("FAKE_INKAN_LOG", log)
	if _, err := toolWrite(pair(t, &fakeWriter{}), fakeInkan(t), writeReq{Op: "ls", Vault: "Private"}, nil); err != nil {
		t.Fatal(err)
	}
	b, _ := os.ReadFile(log)
	if !strings.Contains(string(b), `"verb":"read"`) || !strings.Contains(string(b), "the names of its items") {
		t.Fatalf("%s", b)
	}
}

func TestGetTakesAReadTouch(t *testing.T) {
	log := filepath.Join(t.TempDir(), "log")
	t.Setenv("FAKE_INKAN_LOG", log)
	w := &fakeWriter{}
	if _, err := toolWrite(pair(t, w), fakeInkan(t), writeReq{Op: "get", Vault: "Infra", Item: "cloudflare-api", Field: "token"}, nil); err != nil {
		t.Fatal(err)
	}
	if len(w.got) != 1 || w.got[0].Op != "get" || w.got[0].Vault != "Infra" || w.got[0].Item != "cloudflare-api" || w.got[0].Field != "token" {
		t.Fatalf("unexpected calls: %+v", w.got)
	}
	b, _ := os.ReadFile(log)
	if !strings.Contains(string(b), `"verb":"read"`) || !strings.Contains(string(b), `"cloudflare-api"`) {
		t.Fatalf("%s", b)
	}
}

func TestTryFFsopReadFastPathAndOptOut(t *testing.T) {
	dir := t.TempDir()
	fakeBin := filepath.Join(dir, "fake-ffsop")
	argsFile := filepath.Join(dir, "args.txt")
	script := "#!/bin/sh\nprintf '%s\\n' \"$@\" > " + argsFile + "\nexit 0\n"
	if err := os.WriteFile(fakeBin, []byte(script), 0o755); err != nil {
		t.Fatal(err)
	}
	t.Setenv("INKAN_OP_FFSOP", fakeBin)
	code, handled := tryFFsopRead("Infra", "cloudflare-api", "token")
	if !handled || code != 0 {
		t.Fatalf("expected handled=true code=0, got handled=%v code=%d", handled, code)
	}
	got, _ := os.ReadFile(argsFile)
	if !strings.Contains(string(got), "op://Infra/cloudflare-api/token") {
		t.Fatalf("unexpected ffsop args: %q", got)
	}
	// Opt-out falls back to SDK daemon.
	t.Setenv("INKAN_OP_NO_FFSOP", "1")
	if _, handled := tryFFsopRead("Infra", "cloudflare-api", "token"); handled {
		t.Fatal("expected opt-out to fall back to SDK daemon")
	}
}

func TestRequestsOutsideTheToolsAreRefusedBeforeAnySeal(t *testing.T) {
	for _, r := range []writeReq{{Op: "drop", Vault: "V", Item: "i"}, {Op: "put", Vault: "V", Item: "i"}, {Op: "mv", Vault: "V", Item: "i"}, {Op: "del", Item: "i"}} {
		t.Setenv("FAKE_INKAN_LOG", filepath.Join(t.TempDir(), "log"))
		_, err := toolWrite(pair(t, &fakeWriter{}), fakeInkan(t), r, nil)
		var we *writeErr
		if !errors.As(err, &we) || we.Code != 8 {
			t.Errorf("%+v: %v", r, err)
		}
		if _, e := os.Stat(os.Getenv("FAKE_INKAN_LOG")); e == nil {
			t.Errorf("%+v reached Inkan", r)
		}
	}
}

func TestOnlyThisProgramMayConnect(t *testing.T) {
	dir := t.TempDir()
	l, err := net.ListenUnix("unix", &net.UnixAddr{Name: filepath.Join(dir, "s"), Net: "unix"})
	if err != nil {
		t.Fatal(err)
	}
	defer l.Close()
	self, _ := os.Executable()
	done := make(chan [2]bool)
	go func() {
		c, _ := l.AcceptUnix()
		defer c.Close()
		done <- [2]bool{peerIs(c, self), peerIs(c, "/bin/sh")}
	}()
	c, err := net.Dial("unix", filepath.Join(dir, "s"))
	if err != nil {
		t.Fatal(err)
	}
	defer c.Close()
	if got := <-done; !got[0] || got[1] {
		t.Fatalf("self %v, another program %v", got[0], got[1])
	}
}

func TestFieldsAreFoundAndMadeAsShuhiNamesThem(t *testing.T) {
	sid := "s1"
	it := op.Item{Category: op.ItemCategoryLogin, Sections: []op.ItemSection{{ID: sid, Title: "Server"}},
		Fields: []op.ItemField{{ID: "password", Title: "password", Value: "old"}, {ID: "h", Title: "host", SectionID: &sid, Value: "a"}}}
	setField(&it, "password", "new", false)
	setField(&it, "Server/host", "b", true)
	setField(&it, "Server/port", "22", true)
	setField(&it, "Other/x", "y", false)
	if it.Fields[0].Value != "new" || it.Fields[1].Value != "b" || len(it.Fields) != 4 || len(it.Sections) != 2 {
		t.Fatalf("%+v", it)
	}
	if p := it.Fields[2]; p.Title != "port" || p.FieldType != op.ItemFieldTypeText || p.SectionID == nil || *p.SectionID != sid {
		t.Fatalf("port %+v", p)
	}
	if sdkField(&it, "host") != -1 || sdkField(&it, "Nope/host") != -1 {
		t.Fatal("a section's field found without its section")
	}
	n := op.Item{Category: op.ItemCategoryLogin}
	setField(&n, "password", "p", false)
	if n.Fields[0].ID != "password" || n.Fields[0].FieldType != op.ItemFieldTypeConcealed {
		t.Fatalf("a new login's password is not its own field: %+v", n.Fields[0])
	}
	if !delField(&it, "Server/host") || delField(&it, "Server/host") {
		t.Fatal("del")
	}
	for in, want := range map[string]op.ItemCategory{"API Credential": op.ItemCategoryAPICredentials, "LOGIN": op.ItemCategoryLogin, "secure note": op.ItemCategorySecureNote, "": op.ItemCategoryLogin} {
		if got := category(in); got != want {
			t.Errorf("%q: %s", in, got)
		}
	}
}

type fakeSession struct {
	fakeWriter
	dead bool
}

func (f *fakeSession) alive(context.Context) error {
	if f.dead {
		return errors.New("locked")
	}
	return nil
}

func TestTheHelperWritesOnlyOnceConnected(t *testing.T) {
	inR, inW := io.Pipe()
	outR, outW := io.Pipe()
	sess := &fakeSession{}
	go func() {
		_ = helperLoop("my", inR, outW, func(context.Context) (sdkSession, error) { return sess, nil })
	}()
	enc, dec := json.NewEncoder(inW), json.NewDecoder(outR)
	ask := func(m helperMsg) helperAns {
		_ = enc.Encode(m)
		var a helperAns
		_ = dec.Decode(&a)
		return a
	}
	r := &writeReq{Op: "put", Vault: "V", Item: "i", Field: "f"}
	if a := ask(helperMsg{Op: "write", Req: r}); a.Code != 5 || len(sess.got) != 0 {
		t.Fatalf("before connect: %+v", a)
	}
	if a := ask(helperMsg{Op: "connect"}); a.Out != "connected" {
		t.Fatalf("%+v", a)
	}
	if a := ask(helperMsg{Op: "write", Req: r, Value: []byte("v")}); a.Out != "updated 2" || string(sess.value) != "v" {
		t.Fatalf("%+v", a)
	}
	sess.dead = true
	if a := ask(helperMsg{Op: "alive"}); a.Code != 5 {
		t.Fatalf("%+v", a)
	}
	if a := ask(helperMsg{Op: "write", Req: r}); a.Code != 5 {
		t.Fatalf("a write after the session lapsed: %+v", a)
	}
	inW.Close()
}

func TestTheHelperRefusesAnyParentButFfsop(t *testing.T) {
	if err := cmdSDKHelper("my", strings.NewReader(""), io.Discard); err == nil {
		t.Fatal("ran under go test")
	}
}

func TestTheBuiltInVaultAnswersToTheAppsNames(t *testing.T) {
	builtIn := op.VaultOverview{Title: "Personal", VaultType: op.VaultTypePersonal}
	other := op.VaultOverview{Title: "Infra", VaultType: op.VaultTypeUserCreated}
	for _, n := range []string{"Personal", "Private", "Employee"} {
		if !vaultNamed(builtIn, n) {
			t.Errorf("the built-in vault is not %q", n)
		}
	}
	if vaultNamed(other, "Private") || !vaultNamed(other, "Infra") || vaultNamed(builtIn, "Infra") {
		t.Error("a vault answered to another's name")
	}
}

func TestTheWindowSaysWhatKindOfWriteItIs(t *testing.T) {
	for _, c := range []struct {
		r    writeReq
		want string
	}{
		{writeReq{Op: "put", Vault: "V", Item: "new", Field: "f"}, "create"},
		{writeReq{Op: "put", Vault: "V", Item: "github", Field: "f"}, "write"},
		{writeReq{Op: "rename", Vault: "V", Item: "github", To: "gh"}, "write"},
		{writeReq{Op: "del", Vault: "V", Item: "github"}, "delete"},
		{writeReq{Op: "del", Vault: "V", Item: "github", Field: "f"}, "delete"},
		{writeReq{Op: "mv", Vault: "V", Item: "github", To: "W"}, "move"},
		{writeReq{Op: "ls", Vault: "V", Item: "github"}, "read"},
	} {
		log := filepath.Join(t.TempDir(), "log")
		t.Setenv("FAKE_INKAN_LOG", log)
		if _, err := toolWrite(pair(t, &fakeWriter{exists: "github"}), fakeInkan(t), c.r, []byte("v")); err != nil {
			t.Fatal(err)
		}
		b, _ := os.ReadFile(log)
		if !strings.Contains(string(b), `"verb":"`+c.want+`"`) {
			t.Errorf("%s %s: Inkan was asked %s", c.r.Op, c.r.Item, b)
		}
	}
}

func TestTheAgentsReasonGoesToInkanAsTheirs(t *testing.T) {
	log := filepath.Join(t.TempDir(), "log")
	t.Setenv("FAKE_INKAN_LOG", log)
	t.Setenv("INKAN_OP_REASON", "rotating the CI token")
	if _, err := toolWrite(pair(t, &fakeWriter{exists: "github"}), fakeInkan(t), writeReq{Op: "del", Vault: "V", Item: "github"}, nil); err != nil {
		t.Fatal(err)
	}
	if b, _ := os.ReadFile(log); !strings.Contains(string(b), `"reason":"rotating the CI token"`) {
		t.Fatalf("Inkan was asked %s", b)
	}
}
