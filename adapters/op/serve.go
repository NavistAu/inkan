package main

// inkan-op serve and tool: the commands around writes.go. `inkan-op connect` (main.go) connects serve.

import (
	"context"
	"errors"
	"fmt"
	"io"
	"net"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"time"
)

const keepAlive = 4 * time.Minute // 1Password's approval lapses after 10 idle minutes

// cmdServe waits for writes. It signs in to 1Password only after the Inkan touch of `inkan-op
// signin`, never by itself: 1Password's dialog then always follows a window that said it would.
func cmdServe(account string) error {
	if account == "" {
		return errors.New("inkan-op serve needs --account, the account's name in 1Password's sidebar")
	}
	helper, err := inkanPath()
	if err != nil {
		return err
	}
	var mu sync.Mutex
	var cur *helperConn
	s := server{helper: helper, account: account}
	s.writer = func() (writer, error) {
		mu.Lock()
		defer mu.Unlock()
		if cur == nil {
			return nil, werr(5, "1Password is not connected: run 'inkan-op connect'")
		}
		return cur, nil
	}
	s.alive = func() bool {
		mu.Lock()
		w := cur
		mu.Unlock()
		return w != nil && w.alive(context.Background()) == nil
	}
	s.connect = func() error {
		mu.Lock()
		old := cur
		cur = nil
		mu.Unlock()
		if old != nil {
			old.stop()
		}
		h, err := startHelper(account)
		if err != nil {
			return err
		}
		if _, err := h.ask(helperMsg{Op: "connect"}); err != nil {
			h.stop()
			return err
		}
		mu.Lock()
		cur = h
		mu.Unlock()
		return nil
	}
	go func() {
		for range time.Tick(keepAlive) {
			mu.Lock()
			w := cur
			mu.Unlock()
			if w != nil && w.alive(context.Background()) != nil {
				mu.Lock()
				cur = nil // locked, or the approval lapsed: wait for inkan-op connect
				mu.Unlock()
				w.stop()
				fmt.Fprintln(os.Stderr, "inkan-op serve: 1Password disconnected")
			}
		}
	}()
	l, err := listenWrites()
	if err != nil {
		return err
	}
	announce()
	return serveWrites(l, s)
}

// announce puts serve's socket in Inkan's list of services, so Inkan's menu shows its status.
func announce() {
	home, err := homeDir()
	if err != nil {
		return
	}
	dir := filepath.Join(home, "Library", "Application Support", "inkan", "providers")
	p, err := socketPath()
	if err != nil || os.MkdirAll(dir, 0700) != nil {
		return
	}
	link := filepath.Join(dir, "inkan-op.sock")
	_ = os.Remove(link)
	_ = os.Symlink(p, link)
}

func dialServe() (net.Conn, error) {
	p, err := socketPath()
	if err != nil {
		return nil, err
	}
	c, err := net.Dial("unix", p)
	if err != nil {
		return nil, werr(5, "inkan-op serve is not running: launchd starts it (contrib/au.com.navist.inkan-op.serve.plist); then run 'inkan-op connect'")
	}
	return c, nil
}

// cmdTool is shuhi's @tool:op.cli for writes: OP VAULT/ITEM [FIELD|TARGET] [PUBLIC] [CATEGORY],
// the value on stdin for put. It exits with shuhi's codes.
func cmdTool(args []string) int {
	fail := func(err error) int {
		var we *writeErr
		if errors.As(err, &we) {
			fmt.Fprintln(os.Stderr, we.Msg)
			return we.Code
		}
		fmt.Fprintln(os.Stderr, err)
		return 5
	}
	if len(args) == 1 && args[0] == "batch" { // shuhi's batch protocol: a JSON list of writes on stdin
		return cmdToolBatch(os.Stdin, os.Stdout, fail)
	}
	if len(args) == 2 && args[0] == "ls" && !strings.Contains(args[1], "/") {
		args[1] += "/" // a vault: its item titles
	}
	if len(args) < 2 || !strings.Contains(args[1], "/") {
		return fail(werr(8, "usage: inkan-op tool put|del|rename|mv|ls VAULT/ITEM [FIELD|TARGET] [PUBLIC] [CATEGORY]"))
	}
	v, item, _ := strings.Cut(args[1], "/")
	r := writeReq{Op: args[0], Vault: v, Item: item}
	arg := func(i int) string {
		if len(args) > i {
			return args[i]
		}
		return ""
	}
	switch r.Op {
	case "rename", "mv":
		r.To = arg(2)
	default:
		r.Field, r.Public, r.Category = arg(2), arg(3) == "1", arg(4)
	}
	if err := r.check(); err != nil {
		return fail(err)
	}
	var value []byte
	if r.Op == "put" {
		var err error
		if value, err = io.ReadAll(io.LimitReader(os.Stdin, 1<<20)); err != nil {
			return fail(err)
		}
	}
	helper, err := inkanPath()
	if err != nil {
		return fail(werr(5, "%v", err))
	}
	c, err := dialServe()
	if err != nil {
		return fail(err)
	}
	out, err := toolWrite(c, helper, r, value)
	if err != nil {
		return fail(err)
	}
	fmt.Println(out)
	return 0
}
