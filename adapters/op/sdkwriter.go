package main

// The writer `inkan-op serve` uses: 1Password's SDK, signed in through the desktop app.
// 1Password approves per process, so this session is serve's alone.

import (
	"context"
	"crypto/rand"
	"encoding/json"
	"fmt"
	"sort"
	"strings"

	op "github.com/1password/onepassword-sdk-go"
)

type sdkWriter struct{ c *op.Client }

func newSDKWriter(ctx context.Context, account string) (*sdkWriter, error) {
	c, err := op.NewClient(ctx, op.WithDesktopAppIntegration(account), op.WithIntegrationInfo("inkan-op", Version))
	if err != nil {
		return nil, err
	}
	return &sdkWriter{c}, nil
}

// alive is a harmless call, so that 1Password's approval does not lapse for want of use.
func (s *sdkWriter) alive(ctx context.Context) error {
	_, err := s.c.Vaults().List(ctx)
	return err
}

func (s *sdkWriter) vault(ctx context.Context, title string) (string, error) {
	vs, err := s.c.Vaults().List(ctx)
	if err != nil {
		return "", werr(5, "1Password: %v", err)
	}
	var titles []string
	for _, v := range vs {
		if v.Title == title { // a vault of that very title first, then the built-in one by the app's name
			return v.ID, nil
		}
		titles = append(titles, v.Title)
	}
	for _, v := range vs {
		if vaultNamed(v, title) {
			return v.ID, nil
		}
	}
	sort.Strings(titles)
	return "", werr(4, "no vault %q; 1Password has: %s", title, strings.Join(titles, ", "))
}

// vaultNamed: the SDK titles the built-in vault "Personal" whatever the account; the app, and so inkan-op's
// reads, call it "Private" in a family account and "Employee" in a business one. Any of them names it.
func vaultNamed(v op.VaultOverview, title string) bool {
	if v.VaultType == op.VaultTypePersonal {
		return title == v.Title || title == "Personal" || title == "Private" || title == "Employee"
	}
	return v.Title == title
}

// item finds one item by title; nil if there is none. Two of the same title is refused.
func (s *sdkWriter) item(ctx context.Context, vaultID, title string) (*op.Item, error) {
	items, err := s.c.Items().List(ctx, vaultID)
	if err != nil {
		return nil, werr(5, "1Password: %v", err)
	}
	var id string
	for _, it := range items {
		if it.Title == title {
			if id != "" {
				return nil, werr(65, "two items are titled %q", title)
			}
			id = it.ID
		}
	}
	if id == "" {
		return nil, nil
	}
	it, err := s.c.Items().Get(ctx, vaultID, id)
	if err != nil {
		return nil, werr(5, "1Password: %v", err)
	}
	return &it, nil
}

func (s *sdkWriter) write(r writeReq, value []byte) (string, error) {
	ctx := context.Background()
	vid, err := s.vault(ctx, r.Vault)
	if err != nil || (r.Op == "check" && r.Item == "") { // check: serve asks whether the vault is there, before any window
		return "", err
	}
	it, err := s.item(ctx, vid, r.Item)
	if err != nil {
		return "", err
	}
	if r.Op == "check" { // and whether a put makes the item or changes it, which the window says
		if it == nil {
			return "absent", nil
		}
		return "exists", nil
	}
	if r.Op == "ls" && r.Item == "" {
		items, err := s.c.Items().List(ctx, vid)
		if err != nil {
			return "", werr(5, "1Password: %v", err)
		}
		var names []string
		for _, i := range items {
			names = append(names, i.Title)
		}
		return namesJSON(names), nil
	}
	if it == nil && r.Op != "put" {
		return "", werr(3, "no item %q in %s", r.Item, r.Vault)
	}
	switch r.Op {
	case "get":
		sec := map[string]string{}
		for _, s := range it.Sections {
			sec[s.ID] = s.Title
		}
		fields := map[string]string{}
		for _, f := range it.Fields {
			if f.Value == "" {
				continue
			}
			key := f.Title
			if f.SectionID != nil && sec[*f.SectionID] != "" {
				key = sec[*f.SectionID] + "/" + f.Title
			}
			fields[key] = f.Value
			if r.Field != "" && (key == r.Field || f.Title == r.Field) {
				return f.Value, nil
			}
		}
		if r.Field != "" {
			return "", werr(3, "no field %q in %s", r.Field, r.Item)
		}
		b, _ := json.Marshal(struct {
			Fields map[string]string `json:"fields"`
		}{Fields: fields})
		return string(b), nil
	case "ls": // field labels, <section>/<label> for one in a section; an empty field is no field, as shuhi's get
		sec := map[string]string{}
		for _, s := range it.Sections {
			sec[s.ID] = s.Title
		}
		var names []string
		for _, f := range it.Fields {
			if f.Value == "" {
				continue
			}
			if f.SectionID != nil && sec[*f.SectionID] != "" {
				names = append(names, sec[*f.SectionID]+"/"+f.Title)
			} else {
				names = append(names, f.Title)
			}
		}
		return namesJSON(names), nil
	case "put":
		if it == nil {
			cat := category(r.Category)
			n := op.Item{Category: cat}
			setField(&n, r.Field, string(value), r.Public)
			made, err := s.c.Items().Create(ctx, op.ItemCreateParams{Category: cat, VaultID: vid, Title: r.Item, Fields: n.Fields, Sections: n.Sections})
			if err != nil {
				return "", werr(5, "1Password: %v", err)
			}
			return s.checked(ctx, made, r.Field, string(value), "created")
		}
		setField(it, r.Field, string(value), r.Public)
		return s.put(ctx, *it, r.Field, string(value))
	case "del":
		if r.Field == "" {
			if err := s.c.Items().Delete(ctx, vid, it.ID); err != nil {
				return "", werr(5, "1Password: %v", err)
			}
			return "deleted", nil
		}
		if !delField(it, r.Field) {
			return "", werr(3, "no field %q in %s", r.Field, r.Item)
		}
		return s.put(ctx, *it, "", "")
	case "rename":
		it.Title = r.To
		return s.put(ctx, *it, "", "")
	case "mv":
		if r.To == r.Vault {
			return "updated", nil
		}
		to, err := s.vault(ctx, r.To)
		if err != nil {
			return "", err
		}
		if len(it.Files) > 0 || it.Category == op.ItemCategoryDocument {
			return "", werr(8, "%s holds files, which inkan-op does not move", r.Item)
		}
		if there, err := s.item(ctx, to, r.Item); err != nil || there != nil {
			return "", werr(65, "%s already has an item titled %q", r.To, r.Item)
		}
		notes := it.Notes
		made, err := s.c.Items().Create(ctx, op.ItemCreateParams{Category: it.Category, VaultID: to, Title: it.Title, Fields: it.Fields,
			Sections: it.Sections, Notes: &notes, Tags: it.Tags, Websites: it.Websites})
		if err != nil {
			return "", werr(5, "1Password: %v", err)
		}
		back, err := s.c.Items().Get(ctx, to, made.ID)
		if err != nil || !sameFields(*it, back) {
			return "", werr(5, "the copy in %s does not match; the original is kept", r.To)
		}
		if err := s.c.Items().Delete(ctx, vid, it.ID); err != nil {
			return "", werr(5, "copied to %s, but the original could not be deleted: %v", r.To, err)
		}
		return fmt.Sprintf("updated %d", back.Version), nil
	}
	return "", werr(8, "inkan-op does not write %q", r.Op)
}

func (s *sdkWriter) put(ctx context.Context, it op.Item, field, value string) (string, error) {
	got, err := s.c.Items().Put(ctx, it)
	if err != nil {
		return "", werr(5, "1Password: %v", err)
	}
	return s.checked(ctx, got, field, value, "updated")
}

// checked reads the item back: a write is reported only once 1Password holds the value.
func (s *sdkWriter) checked(ctx context.Context, it op.Item, field, value, verb string) (string, error) {
	back, err := s.c.Items().Get(ctx, it.VaultID, it.ID)
	if err != nil {
		return "", werr(5, "written, but could not be read back: %v", err)
	}
	if field != "" {
		if f := sdkField(&back, field); f < 0 || back.Fields[f].Value != value {
			return "", werr(5, "written, but the value read back is not the one sent")
		}
	}
	return fmt.Sprintf("%s %d", verb, back.Version), nil
}

// category takes shuhi's names ("API Credential", "LOGIN", "secure note"); Login by default.
func category(name string) op.ItemCategory {
	k := strings.NewReplacer(" ", "", "_", "").Replace(strings.ToLower(name))
	for _, c := range []op.ItemCategory{op.ItemCategoryLogin, op.ItemCategorySecureNote, op.ItemCategoryPassword, op.ItemCategoryAPICredentials,
		op.ItemCategoryDatabase, op.ItemCategoryServer, op.ItemCategorySSHKey, op.ItemCategoryEmail, op.ItemCategoryRouter, op.ItemCategorySoftwareLicense} {
		if k == strings.ToLower(string(c)) || k+"s" == strings.ToLower(string(c)) {
			return c
		}
	}
	return op.ItemCategoryLogin
}

// sdkField: a field by "<label>" in no section, or by "<section>/<label>". -1 if none.
func sdkField(it *op.Item, name string) int {
	sec, label := "", name
	if i := strings.Index(name, "/"); i >= 0 {
		sec, label = name[:i], name[i+1:]
	}
	sid := ""
	if sec != "" {
		for _, s := range it.Sections {
			if s.Title == sec {
				sid = s.ID
			}
		}
		if sid == "" {
			return -1
		}
	}
	for i, f := range it.Fields {
		in := ""
		if f.SectionID != nil {
			in = *f.SectionID
		}
		if (f.Title == label || (sec == "" && f.ID == label)) && in == sid {
			return i
		}
	}
	return -1
}

// setField sets a field's value, making the field (and its section) if there is none.
func setField(it *op.Item, name, value string, public bool) {
	if i := sdkField(it, name); i >= 0 {
		it.Fields[i].Value = value
		return
	}
	t := op.ItemFieldTypeConcealed
	if public {
		t = op.ItemFieldTypeText
	}
	f := op.ItemField{ID: newID(), Title: name, FieldType: t, Value: value}
	if i := strings.Index(name, "/"); i >= 0 {
		sec := name[:i]
		f.Title = name[i+1:]
		sid := ""
		for _, s := range it.Sections {
			if s.Title == sec {
				sid = s.ID
			}
		}
		if sid == "" {
			sid = newID()
			it.Sections = append(it.Sections, op.ItemSection{ID: sid, Title: sec})
		}
		f.SectionID = &sid
	} else if name == "password" && (it.Category == op.ItemCategoryLogin || it.Category == op.ItemCategoryPassword) {
		f.ID = "password" // the category's own field
	} else if name == "username" && it.Category == op.ItemCategoryLogin {
		f.ID, f.FieldType = "username", op.ItemFieldTypeText
	} else if name == "credential" && it.Category == op.ItemCategoryAPICredentials {
		f.ID = "credential"
	}
	it.Fields = append(it.Fields, f)
}

func delField(it *op.Item, name string) bool {
	i := sdkField(it, name)
	if i < 0 {
		return false
	}
	it.Fields = append(it.Fields[:i], it.Fields[i+1:]...)
	return true
}

func sameFields(a, b op.Item) bool {
	if a.Title != b.Title || len(a.Fields) != len(b.Fields) || a.Notes != b.Notes {
		return false
	}
	for i := range a.Fields {
		if a.Fields[i].Title != b.Fields[i].Title || a.Fields[i].Value != b.Fields[i].Value {
			return false
		}
	}
	return true
}

// namesJSON is shuhi's ls output: {"names":[...]}, sorted.
func namesJSON(names []string) string {
	sort.Strings(names)
	if names == nil {
		names = []string{}
	}
	b, _ := json.Marshal(map[string][]string{"names": names})
	return string(b)
}

func newID() string {
	b := make([]byte, 13)
	_, _ = rand.Read(b)
	return fmt.Sprintf("%x", b)
}
