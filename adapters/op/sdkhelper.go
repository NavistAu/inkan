package main

// The SDK helper. 1Password's SDK loads a library 1Password signed, which a program with the
// hardened runtime may not load; inkan-op keeps the hardened runtime, because Inkan hands vault
// keys only to a program nothing can be loaded into. So the SDK runs in a copy of inkan-op without
// it, `inkan-op-sdk`, which serve starts and talks to over its stdin and stdout, and nothing else
// can reach. It holds the 1Password session, and does nothing but serve's writes.

import (
	"bufio"
	"context"
	"encoding/json"
	"errors"
	"io"
	"os"
	"os/exec"
	"path/filepath"
	"sync"
)

type helperMsg struct {
	Op    string    `json:"op"` // connect, alive, write
	Req   *writeReq `json:"req,omitempty"`
	Value []byte    `json:"value,omitempty"`
}

type helperAns struct {
	Out   string `json:"out,omitempty"`
	Code  int    `json:"code,omitempty"`
	Error string `json:"error,omitempty"`
}

// helperPath is inkan-op-sdk beside this program.
func helperPath() (string, error) {
	self, err := os.Executable()
	if err != nil {
		return "", err
	}
	self, _ = filepath.EvalSymlinks(self)
	return filepath.Join(filepath.Dir(self), "inkan-op-sdk"), nil
}

// cmdSDKHelper is inkan-op-sdk. It answers only its parent, and only if that is inkan-op beside it:
// run by anything else it would ask 1Password for a session nobody expects.
func cmdSDKHelper(account string, in io.Reader, out io.Writer) error {
	self, _ := os.Executable()
	self, _ = filepath.EvalSymlinks(self)
	parent, _ := filepath.EvalSymlinks(procPath(os.Getppid()))
	if parent == "" || parent != filepath.Join(filepath.Dir(self), "inkan-op") {
		return errors.New("inkan-op-sdk is started by inkan-op serve, and by nothing else")
	}
	return helperLoop(account, in, out, func(ctx context.Context) (sdkSession, error) { return newSDKWriter(ctx, account) })
}

// What the helper needs of the SDK; a fake in tests.
type sdkSession interface {
	writer
	alive(ctx context.Context) error
}

func helperLoop(account string, in io.Reader, out io.Writer, open func(context.Context) (sdkSession, error)) error {
	dec, enc := json.NewDecoder(bufio.NewReader(in)), json.NewEncoder(out)
	var s sdkSession
	for {
		var m helperMsg
		if err := dec.Decode(&m); err != nil {
			return nil // serve has gone
		}
		ans := helperAns{}
		fail := func(err error) {
			var we *writeErr
			if !errors.As(err, &we) {
				we = &writeErr{5, err.Error()}
			}
			ans = helperAns{Code: we.Code, Error: we.Msg}
		}
		switch {
		case m.Op == "connect":
			if w, err := open(context.Background()); err != nil {
				fail(werr(5, "1Password: %v", err))
			} else {
				s, ans.Out = w, "connected"
			}
		case s == nil:
			fail(werr(5, "1Password is not connected: run 'inkan-op connect'"))
		case m.Op == "alive":
			if err := s.alive(context.Background()); err != nil {
				s = nil
				fail(werr(5, "1Password: %v", err))
			} else {
				ans.Out = "alive"
			}
		case m.Op == "write" && m.Req != nil:
			if o, err := s.write(*m.Req, m.Value); err != nil {
				fail(err)
			} else {
				ans.Out = o
			}
		default:
			fail(werr(8, "inkan-op-sdk does not %q", m.Op))
		}
		if err := enc.Encode(ans); err != nil {
			return err
		}
	}
}

// helperConn is serve's side: one helper process, one request at a time.
type helperConn struct {
	mu  sync.Mutex
	cmd *exec.Cmd
	enc *json.Encoder
	dec *json.Decoder
}

func startHelper(account string) (*helperConn, error) {
	p, err := helperPath()
	if err != nil {
		return nil, err
	}
	cmd := exec.Command(p, "sdk-helper", "--account", account)
	cmd.Stderr = os.Stderr
	w, err := cmd.StdinPipe()
	if err != nil {
		return nil, err
	}
	r, err := cmd.StdoutPipe()
	if err != nil {
		return nil, err
	}
	if err := cmd.Start(); err != nil {
		return nil, werr(5, "cannot start inkan-op-sdk: %v", err)
	}
	return &helperConn{cmd: cmd, enc: json.NewEncoder(w), dec: json.NewDecoder(bufio.NewReader(r))}, nil
}

func (h *helperConn) ask(m helperMsg) (string, error) {
	h.mu.Lock()
	defer h.mu.Unlock()
	if err := h.enc.Encode(m); err != nil {
		return "", werr(5, "inkan-op-sdk: %v", err)
	}
	var a helperAns
	if err := h.dec.Decode(&a); err != nil {
		return "", werr(5, "inkan-op-sdk did not answer: %v", err)
	}
	if a.Error != "" {
		return "", &writeErr{a.Code, a.Error}
	}
	return a.Out, nil
}

func (h *helperConn) write(r writeReq, v []byte) (string, error) {
	return h.ask(helperMsg{Op: "write", Req: &r, Value: v})
}

func (h *helperConn) alive(context.Context) error {
	_, err := h.ask(helperMsg{Op: "alive"})
	return err
}

func (h *helperConn) stop() {
	if h.cmd.Process != nil {
		_ = h.cmd.Process.Kill()
		_ = h.cmd.Wait()
	}
}
