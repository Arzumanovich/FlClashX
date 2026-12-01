//go:build windows

package core

import (
	"encoding/binary"
	"errors"
	"fmt"
	"net/netip"
	"os"
	"os/exec"
	"regexp"
	"sort"
	"strings"
	"syscall"
	"time"
	"unsafe"

	"golang.org/x/sys/windows"
)

// The list of running programs and the kill switch used to come from a hidden
// PowerShell (process and connection enumeration, an encoded elevated
// command). Antiviruses read that as a trojan collecting the system, so the
// Core reads the same through the Windows API, and the kill switch runs netsh
// from a plain script.

// --- Running programs -------------------------------------------------------

type runningAppsParams struct {
	Signatures bool `json:"signatures"`
}

type RunningApp struct {
	Path        string   `json:"path"`
	Name        string   `json:"name"`
	Description string   `json:"description"`
	Company     string   `json:"company"`
	Product     string   `json:"product"`
	Version     string   `json:"version"`
	Signer      string   `json:"signer"`
	Started     string   `json:"started"`
	Pids        []int    `json:"pids"`
	Parents     []string `json:"parents"`
	Remotes     []string `json:"remotes"`
}

type snapshotEntry struct {
	parent uint32
	name   string
}

func handleGetRunningApps(params runningAppsParams) []RunningApp {
	entries := map[uint32]snapshotEntry{}
	snapshot, err := windows.CreateToolhelp32Snapshot(windows.TH32CS_SNAPPROCESS, 0)
	if err != nil {
		return []RunningApp{}
	}
	var entry windows.ProcessEntry32
	entry.Size = uint32(unsafe.Sizeof(entry))
	for err = windows.Process32First(snapshot, &entry); err == nil; err = windows.Process32Next(snapshot, &entry) {
		entries[entry.ProcessID] = snapshotEntry{
			parent: entry.ParentProcessID,
			name:   windows.UTF16ToString(entry.ExeFile[:]),
		}
	}
	windows.CloseHandle(snapshot)

	remotes := establishedRemotes()
	type group struct {
		app     *RunningApp
		first   time.Time
		parents map[string]struct{}
		remotes map[string]struct{}
	}
	groups := map[string]*group{}
	for pid, item := range entries {
		if pid == 0 || pid == 4 {
			continue
		}
		info, ok := processInfoOf(pid)
		if !ok || info.path == "" {
			continue
		}
		key := strings.ToLower(info.path)
		current := groups[key]
		if current == nil {
			current = &group{
				app:     &RunningApp{Path: info.path, Name: fileName(info.path)},
				parents: map[string]struct{}{},
				remotes: map[string]struct{}{},
			}
			groups[key] = current
		}
		current.app.Pids = append(current.app.Pids, int(pid))
		if parent, ok := entries[item.parent]; ok && parent.name != "" {
			current.parents[parent.name] = struct{}{}
		}
		for _, remote := range remotes[pid] {
			current.remotes[remote] = struct{}{}
		}
		if !info.created.IsZero() && (current.first.IsZero() || info.created.Before(current.first)) {
			current.first = info.created
		}
	}

	result := make([]RunningApp, 0, len(groups))
	for _, current := range groups {
		app := current.app
		values := versionStrings(app.Path, "FileDescription", "CompanyName", "ProductName", "FileVersion")
		app.Description = values["FileDescription"]
		app.Company = values["CompanyName"]
		app.Product = values["ProductName"]
		app.Version = values["FileVersion"]
		if !current.first.IsZero() {
			app.Started = current.first.Local().Format("2006-01-02 15:04:05")
		}
		app.Parents = sortedKeys(current.parents)
		app.Remotes = sortedKeys(current.remotes)
		sort.Ints(app.Pids)
		if params.Signatures {
			app.Signer = signerOf(app.Path)
		}
		result = append(result, *app)
	}
	sort.Slice(result, func(i, j int) bool {
		return strings.ToLower(result[i].Name) < strings.ToLower(result[j].Name)
	})
	return result
}

func fileName(path string) string {
	if index := strings.LastIndexAny(path, `\/`); index >= 0 {
		return path[index+1:]
	}
	return path
}

func sortedKeys(set map[string]struct{}) []string {
	keys := make([]string, 0, len(set))
	for key := range set {
		keys = append(keys, key)
	}
	sort.Strings(keys)
	return keys
}

// establishedRemotes maps each process to the remote ends of its established
// TCP connections, loopback and unspecified addresses left out.
func establishedRemotes() map[uint32][]string {
	remotes := map[uint32][]string{}
	const established = 5
	read := func(family uint32, rowSize, stateOffset, addrOffset, portOffset, pidOffset, addrSize int) {
		table, ok := ownerTable(procGetExtendedTcpTable, family, tcpTableOwnerPidAll)
		if !ok || len(table) < 4 {
			return
		}
		count := int(binary.LittleEndian.Uint32(table))
		for index := 0; index < count; index++ {
			row := 4 + index*rowSize
			if row+rowSize > len(table) {
				break
			}
			if binary.LittleEndian.Uint32(table[row+stateOffset:]) != established {
				continue
			}
			addr, ok := netip.AddrFromSlice(table[row+addrOffset : row+addrOffset+addrSize])
			if !ok {
				continue
			}
			addr = addr.Unmap()
			if addr.IsLoopback() || addr.IsUnspecified() {
				continue
			}
			port := uint16(table[row+portOffset])<<8 | uint16(table[row+portOffset+1])
			pid := binary.LittleEndian.Uint32(table[row+pidOffset:])
			remotes[pid] = append(remotes[pid], netip.AddrPortFrom(addr, port).String())
		}
	}
	// MIB_TCPROW_OWNER_PID: state, local addr, local port, remote addr,
	// remote port, pid.
	read(windows.AF_INET, 24, 0, 12, 16, 20, 4)
	// MIB_TCP6ROW_OWNER_PID: local addr[16], scope, local port,
	// remote addr[16], scope, remote port, state, pid.
	read(windows.AF_INET6, 56, 48, 24, 44, 52, 16)
	return remotes
}

// versionStrings reads the named StringFileInfo values of an executable's
// version resource, in its own language first.
func versionStrings(path string, keys ...string) map[string]string {
	values := map[string]string{}
	size, err := windows.GetFileVersionInfoSize(path, nil)
	if err != nil || size == 0 {
		return values
	}
	info := make([]byte, size)
	if err := windows.GetFileVersionInfo(path, 0, size, unsafe.Pointer(&info[0])); err != nil {
		return values
	}
	var translations unsafe.Pointer
	var length uint32
	codes := []string{"040904b0", "040904e4", "041904b0", "000004b0"}
	if windows.VerQueryValue(unsafe.Pointer(&info[0]), `\VarFileInfo\Translation`, unsafe.Pointer(&translations), &length) == nil && length >= 4 {
		pair := unsafe.Slice((*uint16)(translations), 2)
		codes = append([]string{fmt.Sprintf("%04x%04x", pair[0], pair[1])}, codes...)
	}
	for _, key := range keys {
		for _, code := range codes {
			var value unsafe.Pointer
			var chars uint32
			block := `\StringFileInfo\` + code + `\` + key
			if windows.VerQueryValue(unsafe.Pointer(&info[0]), block, unsafe.Pointer(&value), &chars) == nil && chars > 0 {
				values[key] = strings.TrimSpace(windows.UTF16ToString(unsafe.Slice((*uint16)(value), chars)))
				break
			}
		}
	}
	return values
}

// --- Signatures -------------------------------------------------------------

var (
	crypt32              = windows.NewLazySystemDLL("crypt32.dll")
	procCryptMsgGetParam = crypt32.NewProc("CryptMsgGetParam")
	procCryptMsgClose    = crypt32.NewProc("CryptMsgClose")
)

const cmsgSignerCertInfoParam = 7

// signerOf names who signed an executable and whether the signature holds,
// as "Name (Valid)"; "NotSigned" for a file without an embedded signature
// (Windows' own files are signed in catalogs instead).
func signerOf(path string) string {
	path16, err := windows.UTF16PtrFromString(path)
	if err != nil {
		return ""
	}
	data := &windows.WinTrustData{
		Size:             uint32(unsafe.Sizeof(windows.WinTrustData{})),
		UIChoice:         windows.WTD_UI_NONE,
		RevocationChecks: windows.WTD_REVOKE_NONE,
		UnionChoice:      windows.WTD_CHOICE_FILE,
		StateAction:      windows.WTD_STATEACTION_VERIFY,
		FileOrCatalogOrBlobOrSgnrOrCert: unsafe.Pointer(&windows.WinTrustFileInfo{
			Size:     uint32(unsafe.Sizeof(windows.WinTrustFileInfo{})),
			FilePath: path16,
		}),
	}
	verifyErr := windows.WinVerifyTrustEx(windows.InvalidHWND, &windows.WINTRUST_ACTION_GENERIC_VERIFY_V2, data)
	data.StateAction = windows.WTD_STATEACTION_CLOSE
	_ = windows.WinVerifyTrustEx(windows.InvalidHWND, &windows.WINTRUST_ACTION_GENERIC_VERIFY_V2, data)

	status := "Valid"
	var errno syscall.Errno
	if verifyErr != nil {
		status = "Invalid"
		if errors.As(verifyErr, &errno) {
			switch uintptr(errno) {
			case uintptr(windows.TRUST_E_NOSIGNATURE), uintptr(windows.TRUST_E_SUBJECT_FORM_UNKNOWN), uintptr(windows.TRUST_E_PROVIDER_UNKNOWN):
				return "NotSigned"
			}
		}
	}
	if name := embeddedSigner(path16); name != "" {
		return name + " (" + status + ")"
	}
	return status
}

func embeddedSigner(path16 *uint16) string {
	var encoding, contentType, formatType uint32
	var store, msg windows.Handle
	err := windows.CryptQueryObject(
		windows.CERT_QUERY_OBJECT_FILE,
		unsafe.Pointer(path16),
		windows.CERT_QUERY_CONTENT_FLAG_PKCS7_SIGNED_EMBED,
		windows.CERT_QUERY_FORMAT_FLAG_BINARY,
		0, &encoding, &contentType, &formatType, &store, &msg, nil,
	)
	if err != nil {
		return ""
	}
	defer windows.CertCloseStore(store, 0)
	defer procCryptMsgClose.Call(uintptr(msg))

	var size uint32
	if r, _, _ := procCryptMsgGetParam.Call(uintptr(msg), cmsgSignerCertInfoParam, 0, 0, uintptr(unsafe.Pointer(&size))); r == 0 || size == 0 {
		return ""
	}
	buf := make([]byte, size)
	if r, _, _ := procCryptMsgGetParam.Call(uintptr(msg), cmsgSignerCertInfoParam, 0, uintptr(unsafe.Pointer(&buf[0])), uintptr(unsafe.Pointer(&size))); r == 0 {
		return ""
	}
	cert, err := windows.CertFindCertificateInStore(
		store,
		windows.X509_ASN_ENCODING|windows.PKCS_7_ASN_ENCODING,
		0,
		windows.CERT_FIND_SUBJECT_CERT,
		unsafe.Pointer(&buf[0]),
		nil,
	)
	if err != nil || cert == nil {
		return ""
	}
	defer windows.CertFreeCertificateContext(cert)
	chars := windows.CertGetNameString(cert, windows.CERT_NAME_SIMPLE_DISPLAY_TYPE, 0, nil, nil, 0)
	if chars <= 1 {
		return ""
	}
	name := make([]uint16, chars)
	windows.CertGetNameString(cert, windows.CERT_NAME_SIMPLE_DISPLAY_TYPE, 0, nil, &name[0], chars)
	return windows.UTF16ToString(name)
}

// --- Kill switch ------------------------------------------------------------

const killSwitchRuleName = "FlClashX kill switch"

// Everything local but the TUN addresses (mihomo's 198.18.0.1/30 and
// fdfe:dcba:9876::1/126), and everything remote but loopback and private
// networks: through TUN or the local proxy a program still works, straight
// out of the network card it does not.
const (
	killSwitchLocal = "0.0.0.0-198.17.255.255,198.18.0.4-255.255.255.255," +
		"::2-fdfe:dcba:9875:ffff:ffff:ffff:ffff:ffff," +
		"fdfe:dcba:9876::4-ffff:ffff:ffff:ffff:ffff:ffff:ffff:ffff"
	killSwitchRemote = "0.0.0.0-9.255.255.255,11.0.0.0-126.255.255.255," +
		"128.0.0.0-172.15.255.255,172.32.0.0-192.167.255.255," +
		"192.169.0.0-255.255.255.255," +
		"::2-fbff:ffff:ffff:ffff:ffff:ffff:ffff:ffff," +
		"fe00::-fe7f:ffff:ffff:ffff:ffff:ffff:ffff:ffff," +
		"fec0::-ffff:ffff:ffff:ffff:ffff:ffff:ffff:ffff"
)

type killSwitchParams struct {
	Programs []string `json:"programs"`
	// The rules' name: each install keeps its own (FlClashX WMA beside Pre).
	Name string `json:"name"`
}

var killSwitchName = regexp.MustCompile(`^[A-Za-z0-9 .\-]{1,64}$`)

// handleApplyKillSwitch replaces the kill switch's firewall rules with one
// per program (full executable paths); with none it only removes them. An
// unelevated Core asks for administrator rights once.
func handleApplyKillSwitch(params killSwitchParams) bool {
	ruleName := killSwitchRuleName
	if killSwitchName.MatchString(params.Name) {
		ruleName = params.Name
	}
	lines := []string{
		"@echo off",
		"chcp 65001 >nul",
		`netsh advfirewall firewall delete rule name="` + ruleName + `" >nul 2>&1`,
	}
	for _, program := range params.Programs {
		if !strings.Contains(program, `\`) || strings.ContainsAny(program, "\"\r\n") {
			continue
		}
		if info, err := os.Stat(program); err != nil || info.IsDir() {
			continue
		}
		// A batch file expands %; doubled, it stays literal.
		quoted := strings.ReplaceAll(program, "%", "%%")
		lines = append(lines, `netsh advfirewall firewall add rule name="`+ruleName+
			`" dir=out action=block enable=yes profile=any program="`+quoted+
			`" localip=`+killSwitchLocal+` remoteip=`+killSwitchRemote+` >nul || exit /b 1`)
	}
	lines = append(lines, "exit /b 0")

	file, err := os.CreateTemp("", "flclashx-kill-switch-*.cmd")
	if err != nil {
		return false
	}
	script := file.Name()
	defer os.Remove(script)
	_, err = file.WriteString(strings.Join(lines, "\r\n") + "\r\n")
	file.Close()
	if err != nil {
		return false
	}
	if windows.GetCurrentProcessToken().IsElevated() {
		cmd := exec.Command("cmd.exe", "/d", "/c", script)
		cmd.SysProcAttr = &syscall.SysProcAttr{HideWindow: true, CreationFlags: windows.CREATE_NO_WINDOW}
		return cmd.Run() == nil
	}
	return runElevated("cmd.exe", `/d /c "`+script+`"`)
}

type shellExecuteInfo struct {
	size        uint32
	mask        uint32
	hwnd        uintptr
	verb        *uint16
	file        *uint16
	parameters  *uint16
	directory   *uint16
	show        int32
	instApp     uintptr
	idList      uintptr
	class       *uint16
	keyClass    uintptr
	hotKey      uint32
	iconMonitor uintptr
	process     windows.Handle
}

var procShellExecuteExW = windows.NewLazySystemDLL("shell32.dll").NewProc("ShellExecuteExW")

const (
	seeMaskNoCloseProcess = 0x00000040
	seeMaskNoAsync        = 0x00000100
	seeMaskFlagNoUI       = 0x00000400
)

// runElevated starts a program through the UAC prompt and waits for it; false
// when the prompt was declined or the program failed.
func runElevated(program, arguments string) bool {
	verb, _ := windows.UTF16PtrFromString("runas")
	file, _ := windows.UTF16PtrFromString(program)
	params, _ := windows.UTF16PtrFromString(arguments)
	info := shellExecuteInfo{
		mask:       seeMaskNoCloseProcess | seeMaskNoAsync | seeMaskFlagNoUI,
		verb:       verb,
		file:       file,
		parameters: params,
		show:       windows.SW_HIDE,
	}
	info.size = uint32(unsafe.Sizeof(info))
	if r, _, _ := procShellExecuteExW.Call(uintptr(unsafe.Pointer(&info))); r == 0 || info.process == 0 {
		return false
	}
	defer windows.CloseHandle(info.process)
	if _, err := windows.WaitForSingleObject(info.process, 5*60*1000); err != nil {
		return false
	}
	var code uint32
	if windows.GetExitCodeProcess(info.process, &code) != nil {
		return false
	}
	return code == 0
}
