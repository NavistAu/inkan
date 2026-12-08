package main

import (
	"encoding/json"
	"errors"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

// the Inkan request a batch made, from the fake's log, and how many keys it sealed
func inkanAsked(t *testing.T, log string) (inkanRequest, []string, string) {
	t.Helper()
	b, _ := os.ReadFile(log)
	var seals []string
	var req inkanRequest
	opens := 0
	for _, l := range strings.Split(strings.TrimSpace(string(b)), "\n") {
		if strings.HasPrefix(l, "seal ") {
			seals = append(seals, l)
		} else if strings.HasPrefix(l, "open ") {
			opens++
			if err := json.Unmarshal([]byte(strings.TrimPrefix(l, "open ")), &req); err != nil {
				t.Fatal(err)
			}
		}
	}
	if opens != 1 {
		t.Fatalf("Inkan opened %d times: %s", opens, b)
	}
	return req, seals, string(b)
}

func TestABatchIsOneWindowWithARowAndAVerbForEachWrite(t *testing.T) {
	log := filepath.Join(t.TempDir(), "log")
	t.Setenv("FAKE_INKAN_LOG", log)
	w := &fakeWriter{exists: "github,old,ci"}
	rs, values, err := parseBatch([]byte(`[
		{"op":"put","path":"Private/new","field":"token","value":"s3cret-one"},
		{"op":"put","path":"Private/github","field":"password","public":false,"value":"s3cret-two"},
		{"op":"del","path":"Infra/old"},
		{"op":"mv","path":"Infra/ci","to":"Private"}]`))
	if err != nil {
		t.Fatal(err)
	}
	got, err := toolBatch(pair(t, w), fakeInkan(t), rs, values)
	if err != nil || len(got) != 4 || got[3].Code != 0 || got[3].Out != "updated 2" {
		t.Fatalf("%+v %v", got, err)
	}
	if len(w.got) != 4 || strings.Join(w.values, ",") != "s3cret-one,s3cret-two,," || w.got[3].To != "Private" {
		t.Fatalf("wrote %+v %q", w.got, w.values)
	}
	req, seals, all := inkanAsked(t, log)
	if len(seals) != 2 || !strings.Contains(seals[0], "--vault Private") || !strings.Contains(seals[1], "--vault Infra") || len(req.Blobs) != 2 {
		t.Fatalf("one key per vault: %q", seals)
	}
	want := []inkanItem{
		{Account: "my", Vault: "Private", Item: "new", Field: "set token", Verb: "create"},
		{Account: "my", Vault: "Private", Item: "github", Field: "set password", Verb: "write"},
		{Account: "my", Vault: "Infra", Item: "old", Field: "delete the item", Verb: "delete"},
		{Account: "my", Vault: "Infra", Item: "ci", Field: "move to Private", Verb: "move"},
		{Account: "my", Vault: "Private", Item: "ci", Field: "move here from Infra", Verb: "move"},
	}
	if req.Use.Verb != "write" || len(req.Use.Items) != len(want) {
		t.Fatalf("the window would show %+v", req.Use)
	}
	for i := range want {
		if req.Use.Items[i] != want[i] {
			t.Errorf("row %d: %+v, want %+v", i, req.Use.Items[i], want[i])
		}
	}
	if strings.Contains(all, "s3cret") {
		t.Fatal("a value reached Inkan")
	}
}

// Today's Inkan refuses an item key it does not know: rows of one kind carry no verb of their own.
func TestABatchOfOneKindSaysItOnceAndNotPerRow(t *testing.T) {
	log := filepath.Join(t.TempDir(), "log")
	t.Setenv("FAKE_INKAN_LOG", log)
	rs := []writeReq{{Op: "del", Vault: "V", Item: "a"}, {Op: "del", Vault: "V", Item: "b", Field: "f"}}
	if _, err := toolBatch(pair(t, &fakeWriter{exists: "a,b"}), fakeInkan(t), rs, [][]byte{nil, nil}); err != nil {
		t.Fatal(err)
	}
	req, seals, all := inkanAsked(t, log)
	if req.Use.Verb != "delete" || len(seals) != 1 || strings.Contains(all, `"items":[{"account":"my","vault":"V","item":"a","field":"delete the item","verb"`) || strings.Count(all, `"verb"`) != 1 {
		t.Fatalf("%s", all)
	}
}

func TestABatchChecksEveryVaultAndItemBeforeAnyWindow(t *testing.T) {
	for _, c := range []struct {
		w    *fakeWriter
		rs   []writeReq
		code int
	}{
		{&fakeWriter{missing: "Gone", exists: "a"}, []writeReq{{Op: "del", Vault: "V", Item: "a"}, {Op: "put", Vault: "Gone", Item: "b", Field: "f"}}, 4},
		{&fakeWriter{exists: "a"}, []writeReq{{Op: "del", Vault: "V", Item: "a"}, {Op: "del", Vault: "V", Item: "nope"}}, 3},
		{&fakeWriter{}, []writeReq{{Op: "put", Vault: "V", Item: "i", Field: "f"}, {Op: "ls", Vault: "V"}}, 8},
	} {
		log := filepath.Join(t.TempDir(), "log")
		t.Setenv("FAKE_INKAN_LOG", log)
		got, err := toolBatch(pair(t, c.w), fakeInkan(t), c.rs, make([][]byte, len(c.rs)))
		var we *writeErr
		if !errors.As(err, &we) || we.Code != c.code || got == nil || len(got) != 0 || len(c.w.got) != 0 {
			t.Errorf("%+v: %v, %+v, wrote %+v", c.rs, err, got, c.w.got)
		}
		if b, _ := os.ReadFile(log); len(b) != 0 {
			t.Errorf("Inkan was asked %s", b)
		}
	}
}

// An item made earlier in the batch may be changed later in it, and one deleted earlier is made again.
func TestABatchKnowsWhatItsEarlierWritesLeave(t *testing.T) {
	log := filepath.Join(t.TempDir(), "log")
	t.Setenv("FAKE_INKAN_LOG", log)
	rs := []writeReq{{Op: "put", Vault: "V", Item: "n", Field: "f"}, {Op: "rename", Vault: "V", Item: "n", To: "m"}, {Op: "del", Vault: "V", Item: "m"}, {Op: "put", Vault: "V", Item: "m", Field: "f"}}
	if _, err := toolBatch(pair(t, &fakeWriter{}), fakeInkan(t), rs, make([][]byte, 4)); err != nil {
		t.Fatal(err)
	}
	req, _, _ := inkanAsked(t, log)
	var verbs []string
	for _, it := range req.Use.Items {
		verbs = append(verbs, it.Verb)
	}
	if strings.Join(verbs, ",") != "create,write,delete,create" {
		t.Fatalf("%v", verbs)
	}
}

func TestABatchStopsAtTheFirstFailureAndSaysWhatItWrote(t *testing.T) {
	w := &fakeWriter{exists: "a,b,c", broken: "b"}
	rs := []writeReq{{Op: "del", Vault: "V", Item: "a"}, {Op: "del", Vault: "V", Item: "b"}, {Op: "del", Vault: "V", Item: "c"}}
	got, err := toolBatch(pair(t, w), fakeInkan(t), rs, make([][]byte, 3))
	if err != nil || len(got) != 2 || got[0].Code != 0 || got[1].Code != 5 || !strings.Contains(got[1].Error, "it broke") {
		t.Fatalf("%+v %v", got, err)
	}
	if len(w.got) != 1 || w.got[0].Item != "a" {
		t.Fatalf("wrote %+v: c is made after b failed", w.got)
	}
	var out strings.Builder
	code := printResults(&out, rs, got, nil, func(e error) int { var we *writeErr; errors.As(e, &we); return we.Code })
	if code != 5 || !strings.HasPrefix(out.String(), `[{"code":0,"out":"updated 2"},{"code":5,`) {
		t.Fatalf("%d %s", code, out.String())
	}
}

func TestNothingInABatchIsWrittenWithoutTheTouch(t *testing.T) {
	t.Setenv("FAKE_INKAN_EXIT", "3")
	w := &fakeWriter{exists: "a"}
	got, err := toolBatch(pair(t, w), fakeInkan(t), []writeReq{{Op: "del", Vault: "V", Item: "a"}, {Op: "put", Vault: "V", Item: "a", Field: "f"}}, make([][]byte, 2))
	var we *writeErr
	if !errors.As(err, &we) || we.Code != 77 || len(got) != 0 || len(w.got) != 0 {
		t.Fatalf("%v %+v, wrote %+v", err, got, w.got)
	}
}

func TestABatchParsesShuhisProtocol(t *testing.T) {
	rs, values, err := parseBatch([]byte(`[{"op":"put","path":"V/i","field":"Sec/f","public":true,"category":"API Credential","value":"x"},{"op":"rename","path":"V/i","to":"j"}]`))
	if err != nil || len(rs) != 2 || rs[0] != (writeReq{Op: "put", Vault: "V", Item: "i", Field: "Sec/f", Public: true, Category: "API Credential"}) ||
		string(values[0]) != "x" || rs[1].To != "j" {
		t.Fatalf("%+v %q %v", rs, values, err)
	}
	for _, bad := range []string{``, `[]`, `{}`, `[{"op":"get","path":"V/i"}]`, `[{"op":"put","path":"V","field":"f"}]`, `[{"op":"put","path":"V/i"}]`} {
		if _, _, err := parseBatch([]byte(bad)); err == nil {
			t.Errorf("%q parsed", bad)
		}
	}
}
