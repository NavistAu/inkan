package main

import (
	"bufio"
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
)

const Version = "0.1.0"

// ErrAuthRefused is returned when Inkan reports nobody approved (exit 3).
var ErrAuthRefused = errors.New("not approved")

// forFlag is set by --for <program> on CLI commands.
var forFlag string

type sealedVault struct {
	Name string
	Blob string
}

func homeDir() (string, error) {
	if h := testVar("INKAN_OP_HOME"); h != "" {
		return h, nil
	}
	return os.UserHomeDir()
}

func dataFile(name string) (string, error) {
	h, err := homeDir()
	if err != nil {
		return "", err
	}
	return filepath.Join(h, ".inkan-op", name), nil
}

func reasonEnv() string {
	if r := os.Getenv("INKAN_OP_REASON"); r != "" {
		return r
	}
	return os.Getenv("SHUHI_REASON")
}

func usage() {
	fmt.Fprintln(os.Stderr, `usage:
  inkan-op serve --account <1Password account name>
  inkan-op connect [--for NAME]
  inkan-op read [--for NAME] op://<vault>/<item>/[<section>/]<field>
  inkan-op get  [--for NAME] op://<vault>/<item>
  inkan-op status
  inkan-op tool get|put|del|rename|mv|ls|batch ...`)
}

func main() {
	args := os.Args[1:]
	if len(args) == 0 {
		usage()
		os.Exit(2)
	}
	// Internal SDK helper child process (spawned only by inkan-op serve).
	if args[0] == "--sdk-helper" {
		if len(args) < 2 {
			fmt.Fprintln(os.Stderr, "inkan-op-sdk: missing account")
			os.Exit(2)
		}
		if err := cmdSDKHelper(args[1], os.Stdin, os.Stdout); err != nil {
			fmt.Fprintln(os.Stderr, err)
			os.Exit(1)
		}
		return
	}

	// Parse leading --for flag if present before or after subcommand.
	sub := args[0]
	rest := args[1:]
	var filtered []string
	for i := 0; i < len(rest); i++ {
		if rest[i] == "--for" && i+1 < len(rest) {
			forFlag = rest[i+1]
			i++
			continue
		}
		filtered = append(filtered, rest[i])
	}

	switch sub {
	case "serve":
		var account string
		for i := 0; i < len(filtered); i++ {
			if filtered[i] == "--account" && i+1 < len(filtered) {
				account = filtered[i+1]
				i++
			}
		}
		if err := cmdServe(account); err != nil {
			fmt.Fprintln(os.Stderr, err)
			os.Exit(1)
		}
	case "connect", "signin":
		os.Exit(cmdConnect())
	case "status":
		os.Exit(cmdStatus())
	case "read":
		os.Exit(cmdRead(filtered))
	case "get":
		os.Exit(cmdGet(filtered))
	case "tool":
		os.Exit(cmdTool(filtered))
	case "-h", "--help", "help":
		usage()
	default:
		usage()
		os.Exit(2)
	}
}

func cmdConnect() int {
	helper, err := inkanPath()
	if err != nil {
		fmt.Fprintln(os.Stderr, err)
		return 1
	}
	c, err := dialServe()
	if err != nil {
		fmt.Fprintln(os.Stderr, err)
		return 5
	}
	out, err := toolSignin(c, helper, "1Password", nil)
	if err != nil {
		fmt.Fprintln(os.Stderr, err)
		if errors.Is(err, ErrAuthRefused) {
			return 3
		}
		return 1
	}
	fmt.Println(out)
	return 0
}

func cmdStatus() int {
	c, err := dialServe()
	if err != nil {
		fmt.Fprintln(os.Stderr, err)
		return 5
	}
	defer c.Close()
	if err := json.NewEncoder(c).Encode(toolMsg{Req: &writeReq{Op: "status"}}); err != nil {
		fmt.Fprintln(os.Stderr, err)
		return 5
	}
	var m serveMsg
	if err := json.NewDecoder(bufio.NewReader(c)).Decode(&m); err != nil {
		fmt.Fprintln(os.Stderr, err)
		return 5
	}
	if m.Error != "" {
		fmt.Fprintln(os.Stderr, m.Error)
		return 1
	}
	fmt.Println(m.Out)
	return 0
}

func parseOpRef(ref string) (vault, item, field string, err error) {
	s, ok := strings.CutPrefix(ref, "op://")
	if !ok {
		return "", "", "", fmt.Errorf("expected op://vault/item[/field], got %q", ref)
	}
	parts := strings.SplitN(s, "/", 3)
	if len(parts) < 2 || parts[0] == "" || parts[1] == "" {
		return "", "", "", fmt.Errorf("expected op://vault/item[/field], got %q", ref)
	}
	vault, item = parts[0], parts[1]
	if len(parts) == 3 {
		field = parts[2]
	}
	return vault, item, field, nil
}

func cmdRead(args []string) int {
	if len(args) != 1 {
		fmt.Fprintln(os.Stderr, "usage: inkan-op read [--for NAME] op://<vault>/<item>/[<section>/]<field>")
		return 2
	}
	vault, item, field, err := parseOpRef(args[0])
	if err != nil || field == "" {
		fmt.Fprintln(os.Stderr, "inkan-op read requires op://<vault>/<item>/[<section>/]<field>")
		return 2
	}
	return runDirectGet(vault, item, field)
}

func cmdGet(args []string) int {
	if len(args) != 1 {
		fmt.Fprintln(os.Stderr, "usage: inkan-op get [--for NAME] op://<vault>/<item>")
		return 2
	}
	vault, item, field, err := parseOpRef(args[0])
	if err != nil {
		fmt.Fprintln(os.Stderr, err)
		return 2
	}
	return runDirectGet(vault, item, field)
}

func runDirectGet(vault, item, field string) int {
	if code, handled := tryFFsopRead(vault, item, field); handled {
		return code
	}
	helper, err := inkanPath()
	if err != nil {
		fmt.Fprintln(os.Stderr, err)
		return 5
	}
	c, err := dialServe()
	if err != nil {
		fmt.Fprintln(os.Stderr, err)
		return 5
	}
	out, err := toolWrite(c, helper, writeReq{Op: "get", Vault: vault, Item: item, Field: field}, nil)
	if err != nil {
		var we *writeErr
		if errors.As(err, &we) {
			fmt.Fprintln(os.Stderr, we.Msg)
			if we.Code == 77 {
				return 3
			}
			return we.Code
		}
		fmt.Fprintln(os.Stderr, err)
		return 1
	}
	fmt.Print(out)
	if field == "" {
		fmt.Println()
	}
	return 0
}

// tryFFsopRead fast-paths read/get through ffsop when ffsop is installed and not disabled.
// Returns (exitCode, true) when ffsop handled the call, or (0, false) to fall back to the SDK daemon.
func tryFFsopRead(vault, item, field string) (int, bool) {
	if os.Getenv("INKAN_OP_NO_FFSOP") == "1" {
		return 0, false
	}
	bin := testVar("INKAN_OP_FFSOP")
	if bin == "" {
		var err error
		bin, err = exec.LookPath("ffsop")
		if err != nil {
			return 0, false
		}
	}
	var args []string
	if f := forName(); f != "" {
		args = append(args, "--for", f)
	}
	if field != "" {
		args = append(args, "read", fmt.Sprintf("op://%s/%s/%s", vault, item, field))
	} else {
		args = append(args, "get", "--reveal", fmt.Sprintf("op://%s/%s", vault, item))
	}
	cmd := exec.Command(bin, args...)
	cmd.Stdin = os.Stdin
	cmd.Stdout = os.Stdout
	cmd.Stderr = os.Stderr
	cmd.Env = os.Environ()
	if r := reasonEnv(); r != "" {
		cmd.Env = append(cmd.Env, "FFSOP_REASON="+r)
	}
	err := cmd.Run()
	if err == nil {
		return 0, true
	}
	var exit *exec.ExitError
	if errors.As(err, &exit) {
		return exit.ExitCode(), true
	}
	return 0, false
}
