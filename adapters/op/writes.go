package main

// Writes, one Inkan touch each (docs/writes.md). `inkan-op serve` holds the 1Password session;
// `inkan-op tool` runs in the caller's process tree, so Inkan's window shows who asks. serve
// keeps the request and a one-time key that only Inkan can open, and only for this build of
// inkan-op: a write happens only for the request the window showed.

import (
	"bufio"
	"crypto/rand"
	"crypto/subtle"
	"encoding/base64"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net"
	"os"
	"path/filepath"
	"strings"
	"time"

	"golang.org/x/sys/unix"
)

// A write, as shuhi's @tool:op.cli takes it: put, del, rename, mv.
type writeReq struct {
	Op       string `json:"op"`
	Account  string `json:"account,omitempty"`
	Vault    string `json:"vault"`
	Item     string `json:"item"`
	Field    string `json:"field,omitempty"`    // put, del; "" deletes the item
	Public   bool   `json:"public,omitempty"`   // put: a plain text field, not concealed
	Category string `json:"category,omitempty"` // put of a new item
	To       string `json:"to,omitempty"`       // rename: the new title; mv: the vault
}

// Exit codes, shuhi's: 3 no such item, 4 no such vault or no access, 5 unavailable,
// 8 not supported, 65 refused, 77 not approved.
type writeErr struct {
	Code int
	Msg  string
}

func (e *writeErr) Error() string { return e.Msg }

func werr(code int, format string, a ...any) error { return &writeErr{code, fmt.Sprintf(format, a...)} }

// The backend: 1Password through the SDK, or a fake in tests.
type writer interface {
	write(r writeReq, value []byte) (string, error)
}

const writeWindow = 60 * time.Second // to send the request; the touch after it has no limit

// connectVault is where signin's window says what 1Password does next. It is no vault, but serve's key
// is sealed as if for one, so that Inkan shows those rows only for a request that holds serve's key.
const connectVault = "1Password app"

func (r writeReq) check() error {
	switch r.Op {
	case "put":
		if r.Field == "" {
			return werr(8, "put needs a field")
		}
	case "get":
	case "del":
	case "ls": // names only: a vault's item titles, or an item's field labels
		return nil
	case "connect": // `inkan-op connect`: serve signs in to 1Password, whose dialog follows Inkan's window
		if r.Account == "" {
			return werr(8, "connecting is part of 'inkan-op connect'")
		}
		return nil
	case "rename", "mv":
		if r.To == "" || r.Field != "" {
			return werr(8, "%s needs a target and no field", r.Op)
		}
	default:
		return werr(8, "inkan-op does not write %q", r.Op)
	}
	if r.Vault == "" || (r.Item == "" && r.Op != "ls") {
		return werr(8, "a write needs a vault and an item")
	}
	return nil
}

// verb is what Inkan's window calls the request; a put makes a new item or changes one.
func (r writeReq) verb(creates bool) string {
	switch {
	case r.Op == "ls" || r.Op == "get":
		return "read"
	case r.Op == "put" && creates:
		return "create"
	case r.Op == "del":
		return "delete"
	case r.Op == "mv":
		return "move"
	}
	return "write"
}

// vaults are those a write touches: a move both.
func (r writeReq) vaults() []string {
	if r.Op == "connect" {
		return []string{connectVault}
	}
	if r.Op == "mv" && r.To != r.Vault {
		return []string{r.Vault, r.To}
	}
	return []string{r.Vault}
}

// What Inkan shows, one row per vault touched.
func (r writeReq) items() []inkanItem {
	field := r.Field
	switch r.Op {
	case "del":
		if field == "" {
			field = "delete the item"
		} else {
			field = "delete " + field
		}
	case "ls":
		if r.Item == "" {
			return []inkanItem{{Account: r.Account, Vault: r.Vault, Item: "the names of its items"}}
		}
		field = "the names of its fields"
	case "rename":
		field = "rename to " + r.To
	case "mv":
		field = "move to " + r.To
	case "put":
		field = "set " + field
	}
	var out []inkanItem
	for i, v := range r.vaults() {
		if i == 1 { // a move's second row is where it lands
			field = "move here from " + r.Vault
		}
		out = append(out, inkanItem{Account: r.Account, Vault: v, Item: r.Item, Field: field})
	}
	return out
}

type serveMsg struct {
	Blobs   []string `json:"blobs,omitempty"`
	Account string   `json:"account,omitempty"` // the account serve writes to, as Inkan shows it
	Verb    string   `json:"verb,omitempty"`    // what Inkan's window calls the request: create, write, delete, move, read
	Out     string   `json:"out,omitempty"`
	Code    int      `json:"code,omitempty"`
	Error   string   `json:"error,omitempty"`
	Verbs   []string `json:"verbs,omitempty"`   // a batch: each write's verb, in order
	Results []result `json:"results,omitempty"` // a batch: each write made, in order, up to the first that failed
}

// result is one write of a batch, as shuhi's batch protocol answers it: code 0 and out, or code and error.
type result struct {
	Code  int    `json:"code"`
	Out   string `json:"out,omitempty"`
	Error string `json:"error,omitempty"`
}

type toolMsg struct {
	Req    *writeReq  `json:"req,omitempty"`
	Batch  []writeReq `json:"batch,omitempty"` // several writes, one window
	Keys   []string   `json:"keys,omitempty"`
	Value  []byte     `json:"value,omitempty"`
	Values [][]byte   `json:"values,omitempty"` // a batch's, one per write
}

func socketPath() (string, error) { return dataFile("serve.sock") }

// handleWrite serves one connection: one request, one approval, one write.
// The serving side: where Inkan is, the account, and the writer while connected.
type server struct {
	helper, account string
	writer          func() (writer, error)
	connect         func() error // signs in to 1Password, whose own dialog shows: only after signin's touch
	alive           func() bool  // 1Password answers now: signing in again then raises no dialog
	trusted         bool         // the peer is this program: anything else may ask only for status
}

func handleWrite(conn net.Conn, s server, now func() time.Time) {
	defer conn.Close()
	enc, dec := json.NewEncoder(conn), json.NewDecoder(bufio.NewReader(io.LimitReader(conn, 4<<20)))
	fail := func(err error) {
		var we *writeErr
		if !errors.As(err, &we) {
			we = &writeErr{5, err.Error()}
		}
		_ = enc.Encode(serveMsg{Code: we.Code, Error: we.Msg})
	}
	_ = conn.SetDeadline(now().Add(writeWindow))
	var first toolMsg
	if err := dec.Decode(&first); err != nil || (first.Req == nil && first.Batch == nil) {
		fail(werr(8, "no request"))
		return
	}
	if first.Batch != nil {
		if !s.trusted {
			fail(werr(4, "only inkan-op may ask serve for this"))
		} else {
			serveBatch(conn, enc, dec, s, first.Batch, fail)
		}
		return
	}
	r := *first.Req
	if r.Op != "connect" { // connect keeps the name signin's vault keys are sealed under: one window opens them and its key
		r.Account = s.account
	}
	if r.Op == "status" { // for Inkan's menu: says nothing but whether 1Password is connected, and what to run if not
		m := serveMsg{Out: "not connected: run 'inkan-op connect'"}
		if _, err := s.writer(); err == nil {
			m = serveMsg{Out: "connected"}
		}
		_ = enc.Encode(m)
		return
	}
	if !s.trusted {
		fail(werr(4, "only inkan-op may ask serve for this"))
		return
	}
	if err := r.check(); err != nil {
		fail(err)
		return
	}
	// A vault 1Password does not have, or no connection, fails here: before Inkan's window, not after its touch.
	verb := r.verb(false)
	if r.Op != "connect" {
		w, err := s.writer()
		if err == nil {
			for _, v := range r.vaults() {
				if _, err = w.write(writeReq{Op: "check", Vault: v, Account: r.Account}, nil); err != nil {
					break
				}
			}
		}
		if err == nil && r.Op == "put" {
			var found string
			if found, err = w.write(writeReq{Op: "check", Vault: r.Vault, Item: r.Item, Account: r.Account}, nil); err == nil {
				verb = r.verb(found == "absent")
			}
		}
		if err != nil {
			fail(err)
			return
		}
	}
	keys, blobs, err := sealKeys(s.helper, r.Account, r.vaults())
	if err != nil {
		fail(err)
		return
	}
	// Signing in: 1Password's own dialog comes only if the window said it would. So serve says now whether it
	// is connected, signin's window says what follows, and after the touch serve does that and nothing else.
	offer := serveMsg{Blobs: blobs, Account: s.account, Verb: verb}
	wasConnected := r.Op == "connect" && s.alive != nil && s.alive()
	if wasConnected {
		offer.Out = "connected"
	}
	if err := enc.Encode(offer); err != nil {
		return
	}
	// The touch takes as long as the person does: Inkan waits for them, and so does serve. The key is still
	// good once, on this connection; inkan-op closing it, as when its caller goes, ends the request.
	_ = conn.SetDeadline(time.Time{})
	var second toolMsg
	if err := dec.Decode(&second); err != nil {
		return // gone, or out of time: nothing is written
	}
	if !keysMatch(second.Keys, keys) {
		fail(werr(77, "not approved"))
		return
	}
	if r.Op == "connect" {
		switch {
		case wasConnected && !s.alive():
			fail(werr(5, "1Password locked while Inkan's window was up: run 'inkan-op connect' again"))
		case wasConnected:
			_ = enc.Encode(serveMsg{Out: "connected"})
		case s.connect == nil:
			fail(werr(8, "cannot connect"))
		default:
			if err := s.connect(); err != nil {
				fail(err)
			} else {
				_ = enc.Encode(serveMsg{Out: "connected"})
			}
		}
		return
	}
	w, err := s.writer()
	if err != nil {
		fail(err)
		return
	}
	out, err := w.write(r, second.Value)
	if err != nil {
		fail(err)
		return
	}
	_ = enc.Encode(serveMsg{Out: out})
}

// sealKeys makes one key per vault, each sealed to its vault and to this build of inkan-op.
func sealKeys(helper, account string, vaults []string) ([][]byte, []string, error) {
	var keys [][]byte
	var blobs []string
	for _, v := range vaults {
		k := make([]byte, 32)
		if _, err := rand.Read(k); err != nil {
			return nil, nil, err
		}
		b, err := inkanRun(helper, k, "seal", "--class", "secret", "--label", "inkan-op write", "--lock",
			"--service", "1Password", "--account", account, "--vault", v)
		if err != nil {
			return nil, nil, err
		}
		keys, blobs = append(keys, k), append(blobs, strings.TrimSpace(string(b)))
	}
	return keys, blobs, nil
}

// keysMatch: the keys the tool sent back are the ones serve sealed, every one.
func keysMatch(got []string, keys [][]byte) bool {
	if len(got) != len(keys) {
		return false
	}
	for i, k := range got {
		b, err := base64.StdEncoding.DecodeString(k)
		if err != nil || subtle.ConstantTimeCompare(b, keys[i]) != 1 {
			return false
		}
	}
	return true
}

// serveWrites accepts writes until the listener closes. Only this program may connect.
func serveWrites(l *net.UnixListener, s server) error {
	self, err := os.Executable()
	if err != nil {
		return err
	}
	for {
		conn, err := l.AcceptUnix()
		if err != nil {
			return err
		}
		t := s
		t.trusted = peerIs(conn, self)
		go handleWrite(conn, t, time.Now)
	}
}

// peerIs: is the program at the other end this one? A check of the path only: what it guards
// is already guarded by Inkan, which opens a key only for this build of inkan-op.
func peerIs(conn *net.UnixConn, self string) bool {
	raw, err := conn.SyscallConn()
	if err != nil {
		return false
	}
	pid := -1
	_ = raw.Control(func(fd uintptr) { pid, err = unix.GetsockoptInt(int(fd), unix.SOL_LOCAL, unix.LOCAL_PEERPID) })
	if err != nil || pid <= 0 {
		return false
	}
	path := procPath(pid)
	if path == "" {
		return false
	}
	a, _ := filepath.EvalSymlinks(path)
	b, _ := filepath.EvalSymlinks(self)
	return a != "" && a == b
}

// listenWrites makes the socket, readable by this user only.
func listenWrites() (*net.UnixListener, error) {
	p, err := socketPath()
	if err != nil {
		return nil, err
	}
	_ = os.Remove(p)
	l, err := net.ListenUnix("unix", &net.UnixAddr{Name: p, Net: "unix"})
	if err != nil {
		return nil, err
	}
	if err := os.Chmod(p, 0600); err != nil {
		l.Close()
		return nil, err
	}
	return l, nil
}

// toolWrite is `inkan-op tool`: it asks serve, then Inkan, then hands serve the keys and the value.
func toolWrite(conn net.Conn, helper string, r writeReq, value []byte) (string, error) {
	defer conn.Close()
	enc, dec := json.NewEncoder(conn), json.NewDecoder(bufio.NewReader(conn))
	if err := enc.Encode(toolMsg{Req: &r}); err != nil {
		return "", werr(5, "inkan-op serve: %v", err)
	}
	var m serveMsg
	if err := dec.Decode(&m); err != nil {
		return "", werr(5, "inkan-op serve did not answer: %v", err)
	}
	if m.Error != "" {
		return "", &writeErr{m.Code, m.Error}
	}
	r.Account = m.Account
	verb := m.Verb
	if verb == "" {
		verb = r.verb(false)
	}
	use := inkanUse{Verb: verb, Service: "1Password", Items: r.items(), For: forName(), Reason: os.Getenv("INKAN_OP_REASON")}
	req, err := json.Marshal(inkanRequest{V: 1, Blobs: m.Blobs, Use: use, Scope: "command"})
	if err != nil {
		return "", err
	}
	out, err := inkanRun(helper, req, "open")
	if err != nil {
		if errors.Is(err, ErrAuthRefused) {
			return "", werr(77, "not approved")
		}
		return "", werr(5, "%v", err)
	}
	var keys []string
	if json.Unmarshal(out, &keys) != nil || len(keys) != len(m.Blobs) {
		return "", werr(5, "Inkan's answer is not a list of the keys asked for")
	}
	if err := enc.Encode(toolMsg{Keys: keys, Value: value}); err != nil {
		return "", werr(5, "inkan-op serve: %v", err)
	}
	m = serveMsg{}
	if err := dec.Decode(&m); err != nil {
		return "", werr(5, "inkan-op serve did not answer: %v", err)
	}
	if m.Error != "" {
		return "", &writeErr{m.Code, m.Error}
	}
	return m.Out, nil
}

// signinRows is what Inkan's window says for `inkan-op connect`: each vault inkan-op keeps the key of, then what
// 1Password does next. Its own dialog never shows unless this window said so first: that it comes, what
// for, and how long it lasts (docs/auth.md). Inkan cuts a text at 64 characters.
func signinRows(account, serveAccount string, vaults []string, connected bool) []inkanItem {
	var rows []inkanItem
	for _, v := range vaults {
		rows = append(rows, inkanItem{Account: account, Vault: v, Item: "inkan-op may read here", Field: "each read asks again, in Inkan"})
	}
	next := inkanItem{Account: account, Vault: connectVault, Item: "Next: 1Password's own Touch ID dialog", Field: "1Password's rule before inkan-op may write to " + serveAccount}
	if connected {
		next.Item, next.Field = "No 1Password dialog this time", "1Password is connected to inkan-op already"
	}
	return append(rows, next, inkanItem{Account: account, Vault: connectVault,
		Item: "inkan-op may write to all of " + serveAccount, Field: "until 1Password locks; each write asks again, in Inkan"})
}

// toolSignin is `inkan-op connect`'s one touch. One Inkan request opens every vault key inkan-op keeps, so the
// vaults in the window are the sealed ones and reads are known to work, and with them serve's one-time
// key, on which serve signs in to 1Password. The vault keys are dropped: opening them was the check.
func toolSignin(conn net.Conn, helper, account string, vaults []sealedVault) (string, error) {
	defer conn.Close()
	if len(vaults) >= inkanMaxBlobs {
		return "", fmt.Errorf("inkan-op has %d vaults, and one Inkan window opens at most %d: run 'inkan-op disconnect', then 'inkan-op connect' with fewer", len(vaults), inkanMaxBlobs-1)
	}
	enc, dec := json.NewEncoder(conn), json.NewDecoder(bufio.NewReader(conn))
	if err := enc.Encode(toolMsg{Req: &writeReq{Op: "connect", Account: account}}); err != nil {
		return "", werr(5, "inkan-op serve: %v", err)
	}
	var m serveMsg
	if err := dec.Decode(&m); err != nil {
		return "", werr(5, "inkan-op serve did not answer: %v", err)
	}
	if m.Error != "" {
		return "", &writeErr{m.Code, m.Error}
	}
	var blobs, names []string
	for _, v := range vaults {
		blobs, names = append(blobs, v.Blob), append(names, v.Name)
	}
	use := inkanUse{Verb: "write", Service: "1Password", Items: signinRows(account, m.Account, names, m.Out == "connected"), For: forName(), Reason: os.Getenv("INKAN_OP_REASON")}
	req, err := json.Marshal(inkanRequest{V: 1, Blobs: append(blobs, m.Blobs...), Use: use, Scope: "command"})
	if err != nil {
		return "", err
	}
	out, err := inkanRun(helper, req, "open")
	if err != nil {
		return "", err // nobody approved is exit 3, as for a read
	}
	var keys []string
	if json.Unmarshal(out, &keys) != nil || len(keys) != len(blobs)+len(m.Blobs) {
		return "", errors.New("Inkan's answer is not a list of the keys asked for")
	}
	if err := enc.Encode(toolMsg{Keys: keys[len(blobs):]}); err != nil {
		return "", werr(5, "inkan-op serve: %v", err)
	}
	m = serveMsg{}
	if err := dec.Decode(&m); err != nil {
		return "", werr(5, "inkan-op serve did not answer: %v", err)
	}
	if m.Error != "" {
		return "", &writeErr{m.Code, m.Error}
	}
	return m.Out, nil
}
