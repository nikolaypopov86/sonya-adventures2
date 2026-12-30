//go:build windows

// Command uninstaller is the Sonya Adventures uninstall helper for Windows.
//
// It is installed next to the game as uninstall.exe and as a Start Menu
// shortcut. The program removes the MSI package (msiexec /x <ProductCode>)
// and, only when the user explicitly chooses so, the data directory named by
// the bootstrap file. Keeping saves and settings is the default.
//
// Interactive flow:
//  1. the helper copies itself into a temporary folder and relaunches from
//     there, so the installed copy is not locked while the MSI is removed;
//  2. it shows a native dialog with three choices (keep data / delete data /
//     cancel) - "keep data" is the default;
//  3. it runs msiexec silently and waits for it;
//  4. only after a successful uninstall and only for the "delete data" choice
//     it validates the bootstrap and deletes the data directory and bootstrap.
//
// The ProductCode is compiled in with
// -ldflags "-X main.productCode={GUID}" and must be the same value that was
// passed to WiX as -d ProductCode=... (see tools/release/windows-msi.sh).
//
// Test / automation modes:
//
//	uninstall.exe --test-mode --keep-data|--delete-data --bootstrap PATH
//	    skips msiexec and the dialogs, validates the bootstrap and either
//	    reports what would be kept or deletes data + bootstrap. --test-mode
//	    requires --bootstrap and one of --keep-data / --delete-data; invalid
//	    input exits non-zero and never deletes anything.
//
//	uninstall.exe --silent [--keep-data|--delete-data] [--bootstrap PATH]
//	                  [--product-code GUID]
//	    no dialogs; without a decision flag the default is to keep data.
//	    Decision flags skip the dialog in interactive mode as well.
//
// Internal flags: --relaunched and --wait-pid PID (set by the first instance
// when it relaunches itself from the temporary folder).
package main

import (
	"errors"
	"flag"
	"fmt"
	"io"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"runtime"
	"strconv"
	"strings"
	"syscall"
	"time"
	"unsafe"

	"github.com/nikolaypopov86/sonya-adventures2/tools/uninstaller/internal/data"
)

// productCode is injected at build time:
//
//	go build -ldflags "-X main.productCode={PRODUCT-GUID}" ./tools/uninstaller
var productCode string

const (
	appTitle = "Sonya Adventures"

	// msiexec exit codes that mean success.
	msiSuccess         = 0
	msiSuccessReboot   = 3010
	msiErrorUserCancel = 1602
	msiErrorInstall    = 1603
	msiErrorUnknown    = 1605
	msiErrorBusy       = 1618
	msiErrorPackage    = 1619
)

type dataDecision int

const (
	decisionUndecided dataDecision = iota
	decisionKeepData
	decisionDeleteData
)

type options struct {
	testMode    bool
	keepData    bool
	deleteData  bool
	silent      bool
	bootstrap   string
	productCode string
	relaunched  bool
	waitPID     int
}

func main() {
	os.Exit(run(os.Args[1:]))
}

func run(args []string) int {
	opts, err := parseArgs(args)
	if err != nil {
		if errors.Is(err, flag.ErrHelp) {
			return 0
		}
		// Parsing failed before we know whether a UI is allowed; never block a
		// headless caller with a message box for a bad command line.
		return fail(options{silent: true}, "Не удалось разобрать параметры", err, 2)
	}

	// The relaunched copy waits for the first instance to exit. The first
	// instance's executable lives in the install directory that msiexec is
	// about to remove, so it must be gone before msiexec starts.
	if opts.relaunched && opts.waitPID > 0 {
		waitForProcess(opts.waitPID, 15*time.Second)
	}

	// Move out of the install directory unless this is a headless test run.
	if !opts.testMode && !opts.relaunched {
		if err := relaunchFromTemp(args); err != nil {
			// Falling back to running in place is better than refusing to
			// uninstall: the MSI may not be able to delete this exe, but the
			// rest of the product is still removed.
			note(opts, "relaunch from a temporary folder failed: %v (continuing in place)", err)
		} else {
			return 0
		}
	}

	if opts.testMode {
		return runTestMode(opts)
	}

	decision := decisionUndecided
	if opts.keepData {
		decision = decisionKeepData
	}
	if opts.deleteData {
		decision = decisionDeleteData
	}
	if decision == decisionUndecided {
		if opts.silent {
			// Default answer: keep saves and settings.
			decision = decisionKeepData
		} else {
			decision = askDecision()
		}
	}
	if decision == decisionUndecided {
		return 0
	}

	code := strings.TrimSpace(opts.productCode)
	if code == "" {
		code = strings.TrimSpace(productCode)
	}
	if code == "" {
		return fail(opts, "Не удалось удалить программу", errors.New("product code is not set; build with -X main.productCode={GUID} or pass --product-code"), 1)
	}
	code, err = normalizeProductCode(code)
	if err != nil {
		return fail(opts, "Не удалось удалить программу", err, 1)
	}

	note(opts, "removing MSI product %s", code)
	if err := uninstallMSI(code); err != nil {
		return fail(opts, "Не удалось удалить программу", err, 1)
	}

	if decision == decisionDeleteData {
		bootstrapPath := opts.bootstrap
		if bootstrapPath == "" {
			bootstrapPath, err = data.ResolveBootstrapPath(data.HostEnv())
			if err != nil {
				return fail(opts, "Программа удалена, но данные удалить не удалось", err, 1)
			}
		}
		out, err := data.DeleteData(data.DeleteOptions{
			BootstrapPath: bootstrapPath,
			Env:           data.HostEnv(),
		})
		if err != nil {
			return fail(opts, "Программа удалена, но данные удалить не удалось; сохранения и настройки остались на месте", err, 1)
		}
		if out.DataRemoved || out.BootstrapRemoved {
			note(opts, "saves, settings and bootstrap removed (data dir %q)", out.DataDir)
		} else {
			note(opts, "no data directory to remove (bootstrap %q)", bootstrapPath)
		}
		infoDialog(opts, appTitle, "Sonya Adventures и сохранённые данные удалены.")
		return 0
	}

	infoDialog(opts, appTitle, "Sonya Adventures удалена. Сохранения и настройки сохранены — их можно использовать после повторной установки.")
	return 0
}

func parseArgs(args []string) (options, error) {
	var opts options
	var help bool

	fs := flag.NewFlagSet("uninstall", flag.ContinueOnError)
	fs.SetOutput(os.Stderr)
	fs.Usage = func() {
		fmt.Fprintf(os.Stderr, "%s uninstall helper\n\n", appTitle)
		fmt.Fprintln(os.Stderr, "Usage: uninstall.exe [--silent] [--keep-data|--delete-data] [--product-code GUID] [--bootstrap PATH]")
		fmt.Fprintln(os.Stderr, "       uninstall.exe --test-mode --keep-data|--delete-data --bootstrap PATH")
		fmt.Fprintln(os.Stderr, "\nWithout --keep-data/--delete-data the helper asks with a dialog (default: keep saves and settings).")
		fmt.Fprintln(os.Stderr, "\nOptions:")
		fs.PrintDefaults()
	}
	fs.BoolVar(&opts.testMode, "test-mode", false, "skip msiexec/dialogs and only exercise data handling (requires --bootstrap and --keep-data or --delete-data)")
	fs.BoolVar(&opts.keepData, "keep-data", false, "keep saves and settings (default)")
	fs.BoolVar(&opts.deleteData, "delete-data", false, "explicitly delete saves, settings and the bootstrap")
	fs.BoolVar(&opts.silent, "silent", false, "do not show dialogs")
	fs.StringVar(&opts.bootstrap, "bootstrap", "", "override the bootstrap file path")
	fs.StringVar(&opts.productCode, "product-code", "", "override the MSI ProductCode injected at build time")
	fs.BoolVar(&opts.relaunched, "relaunched", false, "internal: this process was started from the temporary copy")
	fs.IntVar(&opts.waitPID, "wait-pid", 0, "internal: wait for this PID to exit before uninstalling")
	fs.BoolVar(&help, "help", false, "show this help")
	fs.BoolVar(&help, "h", false, "show this help")

	if err := fs.Parse(args); err != nil {
		return opts, err
	}
	if help {
		fs.Usage()
		return opts, flag.ErrHelp
	}
	if fs.NArg() > 0 {
		return opts, fmt.Errorf("unexpected argument %q", fs.Arg(0))
	}
	if opts.keepData && opts.deleteData {
		return opts, errors.New("--keep-data and --delete-data are mutually exclusive")
	}
	if opts.testMode {
		if opts.bootstrap == "" {
			return opts, errors.New("--test-mode requires --bootstrap PATH")
		}
		if !opts.keepData && !opts.deleteData {
			return opts, errors.New("--test-mode requires exactly one of --keep-data or --delete-data")
		}
		if opts.relaunched || opts.waitPID != 0 {
			return opts, errors.New("--test-mode cannot be combined with the internal relaunch flags")
		}
	}
	if opts.waitPID < 0 {
		return opts, errors.New("--wait-pid must not be negative")
	}
	return opts, nil
}

// runTestMode exercises only the bootstrap/data handling: no msiexec, no
// dialogs and no relaunch. It is used by tools/release/windows/smoke.sh.
func runTestMode(opts options) int {
	env := data.HostEnv()
	if opts.keepData {
		// Validate that the bootstrap and data directory are readable and
		// safe, but never modify anything.
		res, err := data.VerifyBootstrap(data.VerifyOptions{BootstrapPath: opts.bootstrap, Env: env})
		if err != nil {
			fmt.Fprintf(os.Stderr, "sonya-uninstall: keep-data: invalid bootstrap, nothing was changed: %v\n", err)
			return 1
		}
		fmt.Printf("keep-data: bootstrap_present=%t data_dir=%q data_dir_present=%t marker_present=%t; nothing was changed\n",
			res.BootstrapPresent, res.DataDir, res.DataDirExists, res.MarkerPresent)
		return 0
	}

	out, err := data.DeleteData(data.DeleteOptions{BootstrapPath: opts.bootstrap, Env: env})
	if err != nil {
		fmt.Fprintf(os.Stderr, "sonya-uninstall: delete-data failed, nothing was removed unless reported: %v\n", err)
		return 1
	}
	fmt.Printf("delete-data: data_dir=%q data_removed=%t bootstrap_removed=%t already_gone=%t\n",
		out.DataDir, out.DataRemoved, out.BootstrapRemoved, out.AlreadyGone)
	return 0
}

func uninstallMSI(code string) error {
	exe := "msiexec.exe"
	if root := os.Getenv("SystemRoot"); root != "" {
		candidate := filepath.Join(root, "System32", "msiexec.exe")
		if _, err := os.Stat(candidate); err == nil {
			exe = candidate
		}
	}
	cmd := exec.Command(exe, "/x", code, "/qn", "/norestart")
	cmd.SysProcAttr = &syscall.SysProcAttr{HideWindow: true}
	output, err := cmd.CombinedOutput()
	code32 := 0
	if err != nil {
		var exitErr *exec.ExitError
		if errors.As(err, &exitErr) {
			code32 = exitErr.ExitCode()
		} else {
			return fmt.Errorf("start msiexec: %w", err)
		}
	}
	if code32 == msiSuccess || code32 == msiSuccessReboot {
		return nil
	}
	return fmt.Errorf("msiexec /x %s failed with exit code %d (%s)%s", code, code32, msiExitText(code32), msiOutputSuffix(output))
}

func msiExitText(code int) string {
	switch code {
	case msiErrorUserCancel:
		return "установка отменена пользователем"
	case msiErrorInstall:
		return "критическая ошибка установщика"
	case msiErrorUnknown:
		return "продукт не установлен"
	case msiErrorBusy:
		return "другой процесс установки уже выполняется"
	case msiErrorPackage:
		return "не удалось открыть пакет"
	default:
		return "ошибка Windows Installer"
	}
}

func msiOutputSuffix(output []byte) string {
	text := strings.TrimSpace(string(output))
	if text == "" {
		return ""
	}
	if len(text) > 500 {
		text = text[:500] + "…"
	}
	return ": " + text
}

// normalizeProductCode validates {XXXXXXXX-XXXX-XXXX-XXXX-XXXXXXXXXXXX} with
// optional braces and returns the upper-case braced form msiexec expects.
func normalizeProductCode(code string) (string, error) {
	trimmed := strings.TrimSpace(code)
	trimmed = strings.TrimPrefix(trimmed, "{")
	trimmed = strings.TrimSuffix(trimmed, "}")
	if !guidPattern.MatchString(trimmed) {
		return "", fmt.Errorf("invalid product code %q", code)
	}
	return "{" + strings.ToUpper(trimmed) + "}", nil
}

var guidPattern = regexp.MustCompile(`^[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12}$`)

// relaunchFromTemp copies this executable into a fresh temporary folder and
// starts it there with the original arguments plus --relaunched and
// --wait-pid <our pid>. The first instance returns immediately; the copy waits
// for it to exit before removing the product, so the install directory is not
// locked by a running image.
func relaunchFromTemp(args []string) error {
	self, err := os.Executable()
	if err != nil {
		return fmt.Errorf("locate own executable: %w", err)
	}
	dir, err := os.MkdirTemp("", "sonya-adventures-uninstaller-*")
	if err != nil {
		return fmt.Errorf("create temporary folder: %w", err)
	}
	target := filepath.Join(dir, "uninstall.exe")
	if err := copyFile(self, target); err != nil {
		_ = os.RemoveAll(dir)
		return fmt.Errorf("copy helper to %s: %w", target, err)
	}

	childArgs := make([]string, 0, len(args)+4)
	childArgs = append(childArgs, args...)
	childArgs = append(childArgs, "--relaunched", "--wait-pid", strconv.Itoa(os.Getpid()))

	cmd := exec.Command(target, childArgs...)
	// DETACHED_PROCESS | CREATE_NEW_PROCESS_GROUP: the copy must outlive the
	// console window of the first instance. HideWindow keeps console-subsystem
	// builds from flashing a black window.
	cmd.SysProcAttr = &syscall.SysProcAttr{
		CreationFlags: 0x00000008 | 0x00000200,
		HideWindow:    true,
	}
	if err := cmd.Start(); err != nil {
		_ = os.RemoveAll(dir)
		return fmt.Errorf("start temporary copy %s: %w", target, err)
	}
	return nil
}

func copyFile(src, dst string) error {
	in, err := os.Open(src)
	if err != nil {
		return err
	}
	defer in.Close()
	out, err := os.OpenFile(dst, os.O_WRONLY|os.O_CREATE|os.O_EXCL, 0o700)
	if err != nil {
		return err
	}
	if _, err := io.Copy(out, in); err != nil {
		_ = out.Close()
		return err
	}
	return out.Close()
}

// ---------------------------------------------------------------------------
// Win32 UI: TaskDialogIndirect (comctl32 v6) with a MessageBox fallback.
// Only syscall and unsafe are used; there are no external dependencies.

var (
	user32                  = syscall.NewLazyDLL("user32.dll")
	kernel32                = syscall.NewLazyDLL("kernel32.dll")
	procMessageBoxW         = user32.NewProc("MessageBoxW")
	procLoadIconW           = user32.NewProc("LoadIconW")
	procCreateActCtxW       = kernel32.NewProc("CreateActCtxW")
	procActivateActCtx      = kernel32.NewProc("ActivateActCtx")
	procDeactivateActCtx    = kernel32.NewProc("DeactivateActCtx")
	procReleaseActCtx       = kernel32.NewProc("ReleaseActCtx")
	procOpenProcess         = kernel32.NewProc("OpenProcess")
	procWaitForSingleObject = kernel32.NewProc("WaitForSingleObject")
	procCloseHandle         = kernel32.NewProc("CloseHandle")
)

const (
	mbOK                 = 0x00000000
	mbYesNoCancel        = 0x00000003
	mbIconError          = 0x00000010
	mbIconQuestion       = 0x00000020
	mbIconInformation    = 0x00000040
	mbSetForeground      = 0x00010000
	idOK                 = 1
	idCancel             = 2
	idYes                = 6
	idNo                 = 7
	tdfAllowDialogCancel = 0x0008
	tdButtonKeepData     = 100
	tdButtonDeleteData   = 101
	tdButtonCancel       = 102
)

// TASKDIALOG_BUTTON
type taskDialogButton struct {
	id   int32
	text *uint16
}

// TASKDIALOGCONFIG. Field order and padding match commctrl.h on both 32- and
// 64-bit Windows (Go's natural alignment equals the Windows ABI here).
type taskDialogConfig struct {
	cbSize               uint32
	hwndParent           uintptr
	hInstance            uintptr
	flags                uint32
	commonButtons        uint32
	windowTitle          *uint16
	hMainIcon            uintptr
	mainInstruction      *uint16
	content              *uint16
	buttonsCount         uint32
	buttons              *taskDialogButton
	defaultButton        int32
	radioButtonsCount    uint32
	radioButtons         uintptr
	defaultRadioButton   int32
	verificationText     *uint16
	expandedInformation  *uint16
	expandedControlText  *uint16
	collapsedControlText *uint16
	hFooterIcon          uintptr
	footer               *uint16
	callback             uintptr
	callbackData         int
	cxWidth              uint32
}

// ACTCTXW (see CreateActCtxW)
type actCtxW struct {
	cbSize                 uint32
	dwFlags                uint32
	lpSource               *uint16
	wProcessorArchitecture uint16
	wLangId                uint16
	lpAssemblyDirectory    *uint16
	lpResourceName         *uint16
	lpApplicationName      *uint16
	hModule                uintptr
}

// comctlManifest activates Common Controls v6 for this process so that
// TaskDialogIndirect is available without embedding a manifest resource.
const comctlManifest = `<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<assembly xmlns="urn:schemas-microsoft-com:asm.v1" manifestVersion="1.0">
  <dependency>
    <dependentAssembly>
      <assemblyIdentity type="win32" name="Microsoft.Windows.Common-Controls" version="6.0.0.0" processorArchitecture="*" publicKeyToken="6595b64144ccf1df" language="*" />
    </dependentAssembly>
  </dependency>
</assembly>
`

// askDecision shows the three-way choice. The default button is "keep data".
func askDecision() dataDecision {
	const title = "Sonya Adventures — удаление"
	const instruction = "Удалить Sonya Adventures?"
	const content = "Сохранения и настройки хранятся в отдельной папке. Выберите, удалить ли их вместе с программой.\n\nЕсли оставить данные, их можно будет использовать после повторной установки."
	const keepText = "Удалить программу и оставить сохранения и настройки"
	const deleteText = "Удалить программу, сохранения и настройки"
	const cancelText = "Отмена"

	if button, ok := taskDialogChoice(title, instruction, content, keepText, deleteText, cancelText); ok {
		switch button {
		case tdButtonKeepData:
			return decisionKeepData
		case tdButtonDeleteData:
			return decisionDeleteData
		default:
			return decisionUndecided
		}
	}

	// Fallback when comctl32 v6 / TaskDialogIndirect is unavailable: a native
	// MessageBox with the same three-way semantics. Windows localizes the
	// standard Yes/No/Cancel labels itself.
	const fallback = "Удалить программу и оставить сохранения и настройки?\n\n" +
		"Да — удалить только программу, сохранения и настройки оставить (по умолчанию).\n" +
		"Нет — удалить программу, сохранения и настройки.\n" +
		"Отмена — ничего не удалять."
	switch messageBox(title, fallback, mbYesNoCancel|mbIconQuestion|mbSetForeground) {
	case idYes:
		return decisionKeepData
	case idNo:
		return decisionDeleteData
	default:
		return decisionUndecided
	}
}

// taskDialogChoice returns ok=false if TaskDialogIndirect could not be loaded
// or failed, so the caller can fall back to MessageBox.
func taskDialogChoice(title, instruction, content, keepText, deleteText, cancelText string) (button int32, ok bool) {
	// Activate a Common Controls v6 activation context for this call. Writing
	// the manifest to %TEMP% avoids embedding a manifest resource in the exe.
	manifest, err := os.CreateTemp("", "sonya-uninstaller-*.manifest")
	if err == nil {
		_, werr := manifest.WriteString(comctlManifest)
		cerr := manifest.Close()
		path := manifest.Name()
		defer os.Remove(path)
		if werr == nil && cerr == nil {
			if src, e := syscall.UTF16PtrFromString(path); e == nil {
				actx := actCtxW{cbSize: uint32(unsafe.Sizeof(actCtxW{})), lpSource: src}
				h, _, _ := procCreateActCtxW.Call(uintptr(unsafe.Pointer(&actx)))
				runtime.KeepAlive(src)
				if h != 0 && h != ^uintptr(0) {
					defer procReleaseActCtx.Call(h)
					var cookie uintptr
					if r, _, _ := procActivateActCtx.Call(h, uintptr(unsafe.Pointer(&cookie))); r != 0 {
						defer procDeactivateActCtx.Call(0, cookie)
					}
				}
			}
		}
	}

	comctl32 := syscall.NewLazyDLL("comctl32.dll")
	proc := comctl32.NewProc("TaskDialogIndirect")
	if err := proc.Find(); err != nil {
		return 0, false
	}

	titlePtr, _ := syscall.UTF16PtrFromString(title)
	instructionPtr, _ := syscall.UTF16PtrFromString(instruction)
	contentPtr, _ := syscall.UTF16PtrFromString(content)
	keepPtr, _ := syscall.UTF16PtrFromString(keepText)
	deletePtr, _ := syscall.UTF16PtrFromString(deleteText)
	cancelPtr, _ := syscall.UTF16PtrFromString(cancelText)
	buttons := [3]taskDialogButton{
		{id: tdButtonKeepData, text: keepPtr},
		{id: tdButtonDeleteData, text: deletePtr},
		{id: tdButtonCancel, text: cancelPtr},
	}
	cfg := taskDialogConfig{
		cbSize:          uint32(unsafe.Sizeof(taskDialogConfig{})),
		flags:           tdfAllowDialogCancel,
		windowTitle:     titlePtr,
		mainInstruction: instructionPtr,
		content:         contentPtr,
		buttonsCount:    3,
		buttons:         &buttons[0],
		defaultButton:   tdButtonKeepData,
	}
	// A standard question icon (IDI_QUESTION = 32514) in the main icon slot.
	if hicon, _, _ := procLoadIconW.Call(0, 32514); hicon != 0 {
		cfg.hMainIcon = hicon
	}

	var pressed int32
	hresult, _, _ := proc.Call(uintptr(unsafe.Pointer(&cfg)),
		uintptr(unsafe.Pointer(&pressed)),
		0, 0)
	runtime.KeepAlive(&cfg)
	runtime.KeepAlive(&buttons)
	runtime.KeepAlive(titlePtr)
	runtime.KeepAlive(instructionPtr)
	runtime.KeepAlive(contentPtr)
	runtime.KeepAlive(keepPtr)
	runtime.KeepAlive(deletePtr)
	runtime.KeepAlive(cancelPtr)
	if int32(hresult) != 0 {
		return 0, false
	}
	return pressed, true
}

func infoDialog(opts options, title, text string) {
	if opts.silent || opts.testMode {
		return
	}
	messageBox(title, text, mbOK|mbIconInformation|mbSetForeground)
}

func messageBox(title, text string, flags uint32) int32 {
	t, err := syscall.UTF16PtrFromString(title)
	if err != nil {
		return 0
	}
	x, err := syscall.UTF16PtrFromString(text)
	if err != nil {
		return 0
	}
	r, _, _ := procMessageBoxW.Call(0, uintptr(unsafe.Pointer(x)), uintptr(unsafe.Pointer(t)), uintptr(flags))
	runtime.KeepAlive(t)
	runtime.KeepAlive(x)
	return int32(r)
}

// fail reports an error. In interactive mode it shows a message box; in
// headless modes (test/silent) it writes to stderr. It always writes to
// stderr as well so redirected output (CI) is never lost.
func fail(opts options, headline string, err error, exitCode int) int {
	text := headline
	if err != nil {
		text = headline + ": " + err.Error()
	}
	fmt.Fprintf(os.Stderr, "sonya-uninstall: %s\n", text)
	if !opts.silent && !opts.testMode {
		messageBox(appTitle, text, mbOK|mbIconError|mbSetForeground)
	}
	return exitCode
}

func note(opts options, format string, args ...any) {
	fmt.Fprintf(os.Stderr, "sonya-uninstall: "+format+"\n", args...)
}

// waitForProcess waits until pid exits or the timeout elapses. Waiting is
// best-effort: if the process cannot be opened we simply continue.
func waitForProcess(pid int, timeout time.Duration) {
	const synchronize = 0x00100000
	h, _, _ := procOpenProcess.Call(synchronize, 0, uintptr(pid))
	if h == 0 {
		return
	}
	defer procCloseHandle.Call(h)
	procWaitForSingleObject.Call(h, uintptr(timeout.Milliseconds()))
}
