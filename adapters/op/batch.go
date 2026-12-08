package main

// Batches: several writes, one Inkan window (docs/writes.md). `inkan-op tool batch` takes shuhi's batch
// protocol, a JSON list of writes on stdin; serve checks them all, seals one key per vault they touch,
// and the tool opens every key in one Inkan request whose rows are all the writes. serve then writes in
// order and stops at the first failure, saying what it wrote: nothing is rolled back.

import (
	"bufio"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net"
	"os"
	"slices"
	"strings"
	"time"
)

const inkanMaxBlobs = 32 // Inkan's limit on keys in one request

// batchOp is one write as shuhi's batch protocol gives it.
type batchOp struct {
	Op       string `json:"op"`
	Path     string `json:"path"`
	Field    string `json:"field"`
	Public   bool   `json:"public"`
	Category string `json:"category"`
	Value    string `json:"value"`
	To       string `json:"to"`
}

// parseBatch reads the list: the writes, and each one's value (a put's; empty otherwise).
func parseBatch(b []byte) ([]writeReq, [][]byte, error) {
	var ops []batchOp
	if err := json.Unmarshal(b, &ops); err != nil || len(ops) == 0 {
		return nil, nil, werr(8, "batch: want a JSON list of writes on stdin")
	}
	var rs []writeReq
	var values [][]byte
	for i, o := range ops {
		v, item, _ := strings.Cut(o.Path, "/")
		if v == "" || item == "" {
			return nil, nil, werr(8, "batch: write %d: the path is VAULT/ITEM", i+1)
		}
		r := writeReq{Op: o.Op, Vault: v, Item: item, Field: o.Field, Public: o.Public, Category: o.Category, To: o.To}
		if err := checkBatched(r); err != nil {
			return nil, nil, err
		}
		rs, values = append(rs, r), append(values, []byte(o.Value))
	}
	return rs, values, nil
}

// checkBatched: a batch holds writes only (no listing, no connect).
func checkBatched(r writeReq) error {
	if !slices.Contains([]string{"put", "del", "rename", "mv"}, r.Op) {
		return werr(8, "a batch takes put, del, rename and mv, not %q", r.Op)
	}
	return r.check()
}

// planBatch is serve's check before any window: every vault is there, and every item is, or an earlier
// write of the batch makes it. It says each write's verb, and the vaults the batch touches, each once.
func planBatch(w writer, account string, rs []writeReq) ([]string, []string, error) {
	var vaults []string
	exists := map[string]bool{} // vault/item: there, as the batch will have left it
	key := func(v, item string) string { return v + "/" + item }
	verbs := make([]string, len(rs))
	for i, r := range rs {
		for _, v := range r.vaults() {
			if slices.Contains(vaults, v) {
				continue
			}
			if _, err := w.write(writeReq{Op: "check", Vault: v, Account: account}, nil); err != nil {
				return nil, nil, err
			}
			vaults = append(vaults, v)
		}
		k := key(r.Vault, r.Item)
		there, known := exists[k]
		if !known {
			found, err := w.write(writeReq{Op: "check", Vault: r.Vault, Item: r.Item, Account: account}, nil)
			if err != nil {
				return nil, nil, err
			}
			there = found == "exists"
		}
		if !there && r.Op != "put" {
			return nil, nil, werr(3, "no item %q in %s", r.Item, r.Vault)
		}
		verbs[i] = r.verb(!there)
		switch {
		case r.Op == "put":
			exists[k] = true
		case r.Op == "del" && r.Field == "":
			exists[k] = false
		case r.Op == "rename":
			exists[k], exists[key(r.Vault, r.To)] = false, true
		case r.Op == "mv" && r.To != r.Vault:
			exists[k], exists[key(r.To, r.Item)] = false, true
		}
	}
	if len(vaults) > inkanMaxBlobs {
		return nil, nil, werr(65, "a batch touches %d vaults; one Inkan window opens at most %d", len(vaults), inkanMaxBlobs)
	}
	return verbs, vaults, nil
}

// serveBatch is serve's side: check, seal, wait for the keys, then write in order.
func serveBatch(conn net.Conn, enc *json.Encoder, dec *json.Decoder, s server, rs []writeReq, fail func(error)) {
	for i := range rs {
		rs[i].Account = s.account
		if err := checkBatched(rs[i]); err != nil {
			fail(err)
			return
		}
	}
	w, err := s.writer()
	if err != nil {
		fail(err)
		return
	}
	verbs, vaults, err := planBatch(w, s.account, rs)
	if err != nil {
		fail(err)
		return
	}
	keys, blobs, err := sealKeys(s.helper, s.account, vaults)
	if err != nil {
		fail(err)
		return
	}
	if err := enc.Encode(serveMsg{Blobs: blobs, Account: s.account, Verbs: verbs}); err != nil {
		return
	}
	_ = conn.SetDeadline(time.Time{}) // the touch takes as long as the person does, as for one write
	var second toolMsg
	if err := dec.Decode(&second); err != nil {
		return
	}
	if !keysMatch(second.Keys, keys) {
		fail(werr(77, "not approved"))
		return
	}
	if len(second.Values) != len(rs) {
		fail(werr(8, "a value for each write, empty for all but a put"))
		return
	}
	if w, err = s.writer(); err != nil {
		fail(err)
		return
	}
	var done []result
	for i, r := range rs {
		out, err := w.write(r, second.Values[i])
		if err != nil {
			var we *writeErr
			if !errors.As(err, &we) {
				we = &writeErr{5, err.Error()}
			}
			done = append(done, result{Code: we.Code, Error: we.Msg})
			break // the rest are not made, and what was made stays
		}
		done = append(done, result{Out: out})
	}
	_ = enc.Encode(serveMsg{Results: done})
}

// batchVerb is the request's verb: the writes' own when they all have one, else "write".
func batchVerb(verbs []string) string {
	for _, v := range verbs[1:] {
		if v != verbs[0] {
			return "write"
		}
	}
	return verbs[0]
}

// batchItems are the window's rows, every write's. A row carries its own verb only when the writes'
// verbs differ: Inkan before per-row verbs refuses an item key it does not know.
func batchItems(rs []writeReq, account string, verbs []string) []inkanItem {
	mixed := batchVerb(verbs) == "write" && slices.ContainsFunc(verbs, func(v string) bool { return v != "write" })
	var rows []inkanItem
	for i, r := range rs {
		r.Account = account
		for _, it := range r.items() {
			if mixed {
				it.Verb = verbs[i]
			}
			rows = append(rows, it)
		}
	}
	return rows
}

func rowCount(rs []writeReq) int {
	n := 0
	for _, r := range rs {
		n += len(r.items())
	}
	return n
}

// toolBatch is `inkan-op tool batch`'s side: ask serve, open every key in one Inkan request, send the keys
// and values. The results are what serve wrote; an empty list (with the error) is nothing written, and
// nil is not knowing: serve went quiet once it had the keys.
func toolBatch(conn net.Conn, helper string, rs []writeReq, values [][]byte) ([]result, error) {
	defer conn.Close()
	none := []result{}
	if n := rowCount(rs); n > inkanMaxItems {
		return none, werr(65, "a batch of %d rows; one Inkan window shows at most %d: commit fewer at once", n, inkanMaxItems)
	}
	enc, dec := json.NewEncoder(conn), json.NewDecoder(bufio.NewReader(conn))
	if err := enc.Encode(toolMsg{Batch: rs}); err != nil {
		return none, werr(5, "inkan-op serve: %v", err)
	}
	var m serveMsg
	if err := dec.Decode(&m); err != nil {
		return none, werr(5, "inkan-op serve did not answer: %v", err)
	}
	if m.Error != "" {
		return none, &writeErr{m.Code, m.Error}
	}
	if len(m.Verbs) != len(rs) {
		return none, werr(5, "inkan-op serve did not say what each write is")
	}
	use := inkanUse{Verb: batchVerb(m.Verbs), Service: "1Password", Items: batchItems(rs, m.Account, m.Verbs), For: forName(), Reason: os.Getenv("INKAN_OP_REASON")}
	req, err := json.Marshal(inkanRequest{V: 1, Blobs: m.Blobs, Use: use, Scope: "command"})
	if err != nil {
		return none, err
	}
	out, err := inkanRun(helper, req, "open")
	if err != nil {
		if errors.Is(err, ErrAuthRefused) {
			return none, werr(77, "not approved")
		}
		return none, werr(5, "%v", err)
	}
	var keys []string
	if json.Unmarshal(out, &keys) != nil || len(keys) != len(m.Blobs) {
		return none, werr(5, "Inkan's answer is not a list of the keys asked for")
	}
	if err := enc.Encode(toolMsg{Keys: keys, Values: values}); err != nil {
		return none, werr(5, "inkan-op serve: %v", err)
	}
	m = serveMsg{}
	if err := dec.Decode(&m); err != nil {
		return nil, werr(5, "inkan-op serve did not answer once it had the keys: some writes may be made; check before writing again")
	}
	if m.Error != "" {
		return none, &writeErr{m.Code, m.Error}
	}
	return m.Results, nil
}

// cmdToolBatch is `inkan-op tool batch`: prints the results as a JSON list; exits 0 when every write was
// made, else the failing write's code.
func cmdToolBatch(in io.Reader, out io.Writer, fail func(error) int) int {
	b, err := io.ReadAll(io.LimitReader(in, 4<<20))
	if err != nil {
		return fail(err)
	}
	rs, values, err := parseBatch(b)
	if err != nil {
		fmt.Fprintln(out, "[]")
		return fail(err)
	}
	helper, err := inkanPath()
	if err != nil {
		fmt.Fprintln(out, "[]")
		return fail(werr(5, "%v", err))
	}
	c, err := dialServe()
	if err != nil {
		fmt.Fprintln(out, "[]")
		return fail(err)
	}
	results, err := toolBatch(c, helper, rs, values)
	return printResults(out, rs, results, err, fail)
}

func printResults(out io.Writer, rs []writeReq, results []result, err error, fail func(error) int) int {
	if results != nil {
		j, _ := json.Marshal(results)
		fmt.Fprintln(out, string(j))
	}
	if err != nil {
		return fail(err)
	}
	if len(results) == len(rs) && results[len(results)-1].Code == 0 {
		return 0
	}
	if len(results) > 0 && results[len(results)-1].Code != 0 {
		return fail(&writeErr{results[len(results)-1].Code, results[len(results)-1].Error})
	}
	return fail(werr(5, "inkan-op serve stopped after %d of %d writes", len(results), len(rs)))
}
