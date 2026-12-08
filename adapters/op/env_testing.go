//go:build testing

package main

import "os"

const inkanDefault = false

func testVar(name string) string { return os.Getenv(name) }
