package data

import (
	"errors"
	"fmt"
	"io/fs"
	"os"
	"path"
	"path/filepath"
	"strings"
)

// HasMarker reports whether dir contains the .sonya-data.json marker that the
// game writes into every data directory it owns. Only a regular file (possibly
// reached through a symlink) counts.
func HasMarker(dir string) (bool, error) {
	marker := filepath.Join(dir, MarkerFile)
	info, err := os.Stat(marker)
	if err != nil {
		if errors.Is(err, fs.ErrNotExist) {
			return false, nil
		}
		return false, fmt.Errorf("inspect marker %q: %w", marker, err)
	}
	if info.IsDir() {
		return false, fmt.Errorf("marker %q is a directory, not a file", marker)
	}
	return true, nil
}

// ValidateDataDir checks that dir is a plausible Sonya Adventures data
// directory that may be deleted. It rejects:
//   - empty and relative paths;
//   - filesystem roots, drive roots and UNC share roots;
//   - the user's home directory, its parent, and well-known folders directly
//     below home (Documents, Desktop, Downloads, ...);
//   - system directories and anything inside them (Windows, Program Files,
//     Common/Application Data, ProgramData, /etc, /usr, /System, /Library,
//     /Applications, ...);
//   - Windows device paths (\\?\ and \\.\).
//
// The check is purely lexical. DeleteData additionally resolves intermediate
// symlinks and re-validates the resolved path before removing anything.
func ValidateDataDir(dir string, env Env) error {
	env = env.withDefaults()
	goos := env.GOOS

	if strings.TrimSpace(dir) == "" {
		return fmt.Errorf("%w: empty path", ErrRelativePath)
	}
	if strings.IndexByte(dir, 0) >= 0 {
		return fmt.Errorf("%w: path contains a NUL byte", ErrForbiddenPath)
	}
	if goos == "windows" {
		// Device paths bypass normal path processing and can alias any volume.
		if q := strings.ReplaceAll(dir, "/", `\`); strings.HasPrefix(q, `\\?\`) || strings.HasPrefix(q, `\\.\`) {
			return fmt.Errorf("%w: Windows device paths are not supported: %q", ErrForbiddenPath, dir)
		}
	}
	if !isAbsForOS(goos, dir) {
		return fmt.Errorf("%w: %q", ErrRelativePath, dir)
	}

	normal := normalizePath(goos, dir)
	if isRootPath(goos, normal) {
		return fmt.Errorf("%w: %q is a filesystem root", ErrForbiddenPath, dir)
	}

	home := ""
	if h, err := env.homeDir(); err == nil && h != "" && isAbsForOS(goos, h) {
		home = normalizePath(goos, h)
	}

	exact, beneath := protectedPaths(goos, env, home, normal)

	for _, p := range beneath {
		if p == "" {
			continue
		}
		if sameOrUnder(goos, normal, p) {
			return fmt.Errorf("%w: %q is inside the system directory %q", ErrForbiddenPath, dir, p)
		}
	}
	for _, p := range exact {
		if p == "" {
			continue
		}
		if pathEqual(goos, normal, p) {
			return fmt.Errorf("%w: %q is a protected directory", ErrForbiddenPath, dir)
		}
	}
	return nil
}

// protectedPaths returns directories that must never be deleted:
//   - beneath: the directory itself and anything inside it is refused;
//   - exact: only the directory itself is refused (subdirectories may be data
//     directories, e.g. /tmp/TestXxx or ~/Documents/SonyaData).
func protectedPaths(goos string, env Env, home, normal string) (exact, beneath []string) {
	abs := func(p string) string {
		if p == "" || !isAbsForOS(goos, p) {
			return ""
		}
		return normalizePath(goos, p)
	}
	unixHomeExact := func(home string) {
		if home == "" {
			return
		}
		exact = append(exact,
			home,
			path.Dir(home),
			home+"/.config",
			home+"/.local/share",
			home+"/.ssh",
			home+"/.gnupg",
			home+"/Desktop",
			home+"/Documents",
			home+"/Downloads",
		)
	}

	switch goos {
	case "windows":
		drive := strings.TrimRight(strings.TrimSpace(env.getenv("SystemDrive")), `\/`)
		if drive != "" && len(drive) == 2 && drive[1] == ':' {
			exact = append(exact, abs(drive+`\`), abs(drive+`\Users`))
		}
		if v := env.getenv("LOCALAPPDATA"); v != "" {
			exact = append(exact, abs(v))
		}
		if v := env.getenv("APPDATA"); v != "" {
			exact = append(exact, abs(v))
		}
		// Windows, Program Files and ProgramData and everything inside them.
		for _, key := range []string{"SystemRoot", "windir", "ProgramFiles", "ProgramFiles(x86)", "ProgramW6432", "ProgramData"} {
			if v := env.getenv(key); v != "" {
				beneath = append(beneath, abs(v))
			}
		}
		if drive != "" && len(drive) == 2 && drive[1] == ':' {
			beneath = append(beneath,
				abs(drive+`\Windows`),
				abs(drive+`\Program Files`),
				abs(drive+`\Program Files (x86)`),
				abs(drive+`\ProgramData`),
			)
		}
		if home != "" {
			exact = append(exact, home, path.Dir(home))
			for _, sub := range []string{"AppData", "AppData/Local", "AppData/Roaming", "AppData/LocalLow", "Desktop", "Documents", "Downloads", ".ssh", ".gnupg"} {
				exact = append(exact, home+"/"+sub)
			}
		}

	case "darwin":
		beneath = append(beneath,
			"/System", "/Library", "/Applications", "/bin", "/sbin", "/usr",
			"/etc", "/dev", "/cores", "/opt",
			"/private/etc", "/private/var/db", "/private/var/root", "/private/var/log",
			"/var/db", "/var/root", "/var/log",
		)
		exact = append(exact, "/tmp", "/var", "/private", "/private/tmp", "/private/var", "/Users", "/home", "/Volumes")
		unixHomeExact(home)

	default: // linux and other Unix-like systems
		beneath = append(beneath,
			"/bin", "/boot", "/dev", "/etc", "/lib", "/lib32", "/lib64", "/libx32",
			"/opt", "/proc", "/root", "/run", "/sbin", "/srv", "/sys", "/usr", "/snap",
			"/var/lib", "/var/log", "/var/cache", "/var/spool", "/var/mail", "/var/opt", "/var/db",
		)
		exact = append(exact,
			"/home", "/media", "/mnt", "/lost+found",
			"/tmp", "/var", "/var/tmp", "/var/www",
		)
		unixHomeExact(home)
	}
	return exact, beneath
}

// IsAbsForOS reports whether p is an absolute path in the syntax of goos.
func IsAbsForOS(goos, p string) bool {
	return isAbsForOS(goos, p)
}

func isAbsForOS(goos, p string) bool {
	if goos == "windows" {
		// Drive-qualified absolute path: C:\... or C:/...
		if len(p) >= 3 && isASCIILetter(p[0]) && p[1] == ':' && (p[2] == '\\' || p[2] == '/') {
			return true
		}
		// UNC path: \\server\share or //server/share (at least a server name).
		if strings.HasPrefix(p, `\\`) || strings.HasPrefix(p, "//") {
			rest := strings.TrimLeft(p, `\/`)
			return rest != ""
		}
		return false
	}
	return strings.HasPrefix(p, "/")
}

func isASCIILetter(b byte) bool {
	return (b >= 'a' && b <= 'z') || (b >= 'A' && b <= 'Z')
}

// normalizePath cleans p without depending on the host OS. Windows paths are
// converted to forward slashes, UNC prefixes are preserved and letter case is
// left untouched (comparisons fold case on Windows).
func normalizePath(goos, p string) string {
	if goos != "windows" {
		return path.Clean(p)
	}
	q := strings.ReplaceAll(p, `\`, "/")
	unc := strings.HasPrefix(q, "//")
	if unc {
		q = strings.TrimLeft(q, "/")
	}
	q = path.Clean(q)
	if unc {
		return "//" + q
	}
	return q
}

func isRootPath(goos, normal string) bool {
	if goos == "windows" {
		if (len(normal) == 2 && isASCIILetter(normal[0]) && normal[1] == ':') ||
			(len(normal) == 3 && isASCIILetter(normal[0]) && normal[1] == ':' && normal[2] == '/') {
			return true
		}
		if strings.HasPrefix(normal, "//") {
			// \\server\share (exactly two components) is a share root.
			return len(strings.Split(strings.TrimPrefix(normal, "//"), "/")) == 2
		}
		return false
	}
	return normal == "/"
}

func pathEqual(goos, a, b string) bool {
	if goos == "windows" {
		return strings.EqualFold(a, b)
	}
	return a == b
}

func pathHasPrefix(goos, s, prefix string) bool {
	if len(s) < len(prefix) {
		return false
	}
	if goos == "windows" {
		return strings.EqualFold(s[:len(prefix)], prefix)
	}
	return strings.HasPrefix(s, prefix)
}

// sameOrUnder reports whether child is parent itself or inside it. Both paths
// must already be normalized for goos.
func sameOrUnder(goos, child, parent string) bool {
	if parent == "" {
		return false
	}
	if pathEqual(goos, child, parent) {
		return true
	}
	prefix := parent
	if !strings.HasSuffix(prefix, "/") {
		prefix += "/"
	}
	return pathHasPrefix(goos, child, prefix)
}
