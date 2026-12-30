//go:build !windows

// Command uninstaller is the Windows-only uninstall helper. On other systems
// this stub keeps `go build ./...`, `go vet ./...` and `go test ./...` green;
// the real implementation lives in main_windows.go.
package main

import "fmt"

func main() {
	fmt.Println("Windows only")
}
