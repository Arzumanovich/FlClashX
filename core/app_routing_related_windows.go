//go:build windows

package core

import (
	"fmt"
	"io/fs"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"sort"
	"strings"
	"sync"
	"syscall"
	"time"
	"unsafe"

	"github.com/metacubex/mihomo/log"
	"golang.org/x/sys/windows"
	"golang.org/x/sys/windows/registry"
)

// --- Stable paths ---------------------------------------------------------------

// A chosen app keeps its place across updates: Store apps move to a new
// package folder (OpenAI.ChatGPT-Desktop_1.2025.1.0_x64__2p2nqsd0c76g0) and
// Squirrel apps to a new versioned one (Discord's app-1.0.9181). The stable
// path drops those versions, so the old path still names the new executable.
func stableAppPath(path string) string {
	if path == "" {
		return ""
	}
	parts := strings.Split(strings.ToLower(filepath.Clean(path)), `\`)
	for index, part := range parts {
		if index > 0 && parts[index-1] == "windowsapps" {
			if pkg, ok := parsePackageFolder(part); ok {
				parts[index] = pkg.name + "__" + pkg.publisherID
			}
			continue
		}
		if versionedFolder.MatchString(part) {
			parts[index] = "*"
		}
	}
	return strings.Join(parts, `\`)
}

type storePackage struct {
	// OpenAI.ChatGPT-Desktop
	name string
	// The publisher's hash, the same for every package it signs.
	publisherID string
}

// Name_Version_Architecture_ResourceId_PublisherId; the resource id is
// usually empty, which leaves the double underscore.
var packageFolder = regexp.MustCompile(`^([^_]+)_[^_]+_[^_]*_[^_]*_([a-z0-9]{13})$`)

func parsePackageFolder(folder string) (storePackage, bool) {
	match := packageFolder.FindStringSubmatch(strings.ToLower(folder))
	if match == nil {
		return storePackage{}, false
	}
	return storePackage{name: match[1], publisherID: match[2]}, true
}

// packageOf is the Store package an executable belongs to.
func packageOf(path string) (storePackage, bool) {
	parts := strings.Split(strings.ToLower(filepath.Clean(path)), `\`)
	for index := 1; index < len(parts); index++ {
		if parts[index-1] == "windowsapps" {
			return parsePackageFolder(parts[index])
		}
	}
	return storePackage{}, false
}

// vendorOf is the part of a package name before its first dot: OpenAI for
// OpenAI.ChatGPT-Desktop and OpenAI.CodexPrimaryRuntime.
func (pkg storePackage) vendor() string {
	vendor, _, _ := strings.Cut(pkg.name, ".")
	return vendor
}

// relatedPackage tells whether path lives in a Store package of the same
// publisher and vendor as a chosen app's: ChatGPT runs Codex's node.exe from
// OpenAI.CodexPrimaryRuntime, which shares OpenAI's publisher hash.
func relatedPackage(apps []appRoute, path string) (string, bool) {
	pkg, ok := packageOf(path)
	if !ok {
		return "", false
	}
	for _, app := range apps {
		if app.path == "" {
			continue
		}
		own, ok := packageOf(app.path)
		if ok && own.publisherID == pkg.publisherID && own.vendor() == pkg.vendor() {
			return app.name, true
		}
	}
	return "", false
}

func relatedProcessesOn() bool {
	appRouting.RLock()
	defer appRouting.RUnlock()
	return appRouting.enabled && appRouting.relatedProcesses
}

// --- Process tracking ---------------------------------------------------------------

// The resolver walks a connection's process up to a chosen app, but the walk
// stops at a parent that already exited: a launcher that starts a helper and
// quits, or Codex's runtime started through a short-lived shim. The tracker
// snapshots the process table every two seconds while app routing is on and
// marks every process a chosen app started, its children too, before their
// parents go.

const defaultTrackInterval = 2 * time.Second

type trackMark struct {
	created time.Time
	app     string
}

var tracker struct {
	sync.Mutex
	marks    map[uint32]trackMark
	stop     chan struct{}
	interval time.Duration
}

// setProcessTracking starts, stops or re-paces the tracker; the app sets how
// often it looks (the «Слежение за процессами» interval).
func setProcessTracking(on bool, interval time.Duration) {
	if interval <= 0 {
		interval = defaultTrackInterval
	}
	tracker.Lock()
	defer tracker.Unlock()
	if on == (tracker.stop != nil) && (!on || interval == tracker.interval) {
		return
	}
	if tracker.stop != nil {
		close(tracker.stop)
		tracker.stop = nil
	}
	if !on {
		tracker.marks = nil
		return
	}
	stop := make(chan struct{})
	tracker.stop = stop
	tracker.interval = interval
	go func() {
		ticker := time.NewTicker(interval)
		defer ticker.Stop()
		for {
			trackOnce()
			select {
			case <-stop:
				return
			case <-ticker.C:
			}
		}
	}()
}

type trackedProcess struct {
	pid, parent uint32
	info        processInfo
}

func trackOnce() {
	apps, enabled := appRoutes()
	if !enabled {
		return
	}
	snapshot, err := windows.CreateToolhelp32Snapshot(windows.TH32CS_SNAPPROCESS, 0)
	if err != nil {
		return
	}
	var processes []trackedProcess
	var entry windows.ProcessEntry32
	entry.Size = uint32(unsafe.Sizeof(entry))
	for err = windows.Process32First(snapshot, &entry); err == nil; err = windows.Process32Next(snapshot, &entry) {
		if entry.ProcessID <= 4 {
			continue
		}
		info, ok := processInfoOf(entry.ProcessID)
		if !ok {
			continue
		}
		processes = append(processes, trackedProcess{pid: entry.ProcessID, parent: entry.ParentProcessID, info: info})
	}
	windows.CloseHandle(snapshot)
	// Parents start before their children.
	sort.Slice(processes, func(i, j int) bool {
		return processes[i].info.created.Before(processes[j].info.created)
	})

	tracker.Lock()
	defer tracker.Unlock()
	if tracker.stop == nil {
		return
	}
	old := tracker.marks
	marks := make(map[uint32]trackMark, len(old))
	for _, process := range processes {
		if mark, ok := old[process.pid]; ok && mark.created.Equal(process.info.created) {
			marks[process.pid] = mark
			continue
		}
		if name, _, ok := matchAppPath(apps, process.info.path); ok {
			marks[process.pid] = trackMark{created: process.info.created, app: name}
			continue
		}
		// A browser or Explorer started from an app is the user's own, not
		// the app's helper.
		if isStandaloneProgram(process.info.path) {
			continue
		}
		if parent, ok := marks[process.parent]; ok && !parent.created.After(process.info.created) {
			marks[process.pid] = trackMark{created: process.info.created, app: parent.app}
			continue
		}
		// A parent that exited since the last snapshot, marked then.
		if parent, ok := old[process.parent]; ok && !parent.created.After(process.info.created) {
			marks[process.pid] = trackMark{created: process.info.created, app: parent.app}
		}
	}
	tracker.marks = marks
}

// trackedApp is the chosen app the tracker marked pid for.
func trackedApp(pid uint32) (string, bool) {
	info, ok := processInfoOf(pid)
	if !ok {
		return "", false
	}
	tracker.Lock()
	defer tracker.Unlock()
	mark, ok := tracker.marks[pid]
	if !ok || !mark.created.Equal(info.created) {
		return "", false
	}
	return mark.app, true
}

// --- Running chosen apps ----------------------------------------------------------------

type RoutedProcess struct {
	App  string `json:"app"`
	Path string `json:"path"`
	Pid  uint32 `json:"pid"`
	// self, child, folder, publisher, package
	Reason string `json:"reason"`
}

// routedRunning lists the processes that go the chosen apps' way now.
func routedRunning() []RoutedProcess {
	apps, _ := appRoutes()
	result := []RoutedProcess{}
	if len(apps) == 0 {
		return result
	}
	snapshot, err := windows.CreateToolhelp32Snapshot(windows.TH32CS_SNAPPROCESS, 0)
	if err != nil {
		return result
	}
	defer windows.CloseHandle(snapshot)
	related := relatedProcessesOn()
	var entry windows.ProcessEntry32
	entry.Size = uint32(unsafe.Sizeof(entry))
	for err = windows.Process32First(snapshot, &entry); err == nil; err = windows.Process32Next(snapshot, &entry) {
		pid := entry.ProcessID
		if pid <= 4 {
			continue
		}
		info, ok := processInfoOf(pid)
		if !ok {
			continue
		}
		if name, reason, ok := matchAppPath(apps, info.path); ok {
			result = append(result, RoutedProcess{App: name, Path: info.path, Pid: pid, Reason: reason})
			continue
		}
		if !related {
			continue
		}
		if name, ok := trackedApp(pid); ok {
			result = append(result, RoutedProcess{App: name, Path: info.path, Pid: pid, Reason: appMatchChild})
		}
	}
	return result
}

// --- Closing programs ------------------------------------------------------------------

// killPrograms ends every process whose executable is one of paths, the way
// Task Manager's End task does; it answers the paths it ended.
func killPrograms(paths []string) []string {
	wanted := map[string]string{}
	for _, path := range paths {
		if path != "" {
			wanted[strings.ToLower(filepath.Clean(path))] = path
		}
	}
	killed := map[string]bool{}
	snapshot, err := windows.CreateToolhelp32Snapshot(windows.TH32CS_SNAPPROCESS, 0)
	if err != nil {
		return []string{}
	}
	defer windows.CloseHandle(snapshot)
	var entry windows.ProcessEntry32
	entry.Size = uint32(unsafe.Sizeof(entry))
	for err = windows.Process32First(snapshot, &entry); err == nil; err = windows.Process32Next(snapshot, &entry) {
		info, ok := processInfoOf(entry.ProcessID)
		if !ok {
			continue
		}
		original, ok := wanted[strings.ToLower(filepath.Clean(info.path))]
		if !ok {
			continue
		}
		handle, err := windows.OpenProcess(windows.PROCESS_TERMINATE, false, entry.ProcessID)
		if err != nil {
			continue
		}
		if windows.TerminateProcess(handle, 1) == nil {
			killed[original] = true
		}
		windows.CloseHandle(handle)
	}
	result := make([]string, 0, len(killed))
	for path := range killed {
		result = append(result, path)
	}
	sort.Strings(result)
	return result
}

// --- Kill switch programs ---------------------------------------------------------------

// Enough for a vendor's suite; netsh writes one rule per program.
const maxKillSwitchPrograms = 400

// killSwitchPrograms is every executable the kill switch blocks: the chosen
// ones, and with expand the programs in their folders (the version folder
// dropped, so an update's new folder is covered when the rules are written
// again), the programs in the folder patterns, the running programs of the
// publisher patterns, the processes the chosen apps started, and the
// programs of their Store packages and the same publisher's.
func killSwitchPrograms(args killSwitchExpandArgs) []string {
	seen := map[string]bool{}
	result := []string{}
	add := func(path string) {
		key := strings.ToLower(filepath.Clean(path))
		if seen[key] || len(result) >= maxKillSwitchPrograms {
			return
		}
		if info, err := os.Stat(path); err != nil || info.IsDir() {
			return
		}
		seen[key] = true
		result = append(result, path)
	}
	for _, program := range args.Programs {
		add(program)
	}
	if !args.Expand {
		return result
	}
	for _, program := range args.Programs {
		if pkg, ok := packageOf(program); ok {
			for _, folder := range relatedPackageFolders(program, pkg) {
				walkExecutables(folder, add)
			}
			continue
		}
		if folder := helperFolder(program); folder != "" {
			walkExecutables(folder, add)
		}
	}
	for _, folder := range args.Folders {
		walkExecutables(folder, add)
	}
	publishers := make([]string, 0, len(args.Publishers))
	for _, publisher := range args.Publishers {
		if publisher = strings.ToLower(strings.TrimSpace(publisher)); publisher != "" {
			publishers = append(publishers, publisher)
		}
	}
	for _, process := range routedRunning() {
		add(process.Path)
	}
	if len(publishers) > 0 {
		for _, app := range handleGetRunningApps(runningAppsParams{}) {
			company := strings.ToLower(app.Company)
			for _, publisher := range publishers {
				if strings.Contains(company, publisher) {
					add(app.Path)
					break
				}
			}
		}
	}
	return result
}

// relatedPackageFolders are the installed folders of the Store packages that
// share program's publisher hash and vendor, its own included.
func relatedPackageFolders(program string, pkg storePackage) []string {
	parts := strings.Split(filepath.Clean(program), `\`)
	var root string
	for index := 1; index < len(parts); index++ {
		if strings.EqualFold(parts[index-1], "windowsapps") {
			root = strings.Join(parts[:index], `\`)
			break
		}
	}
	if root == "" {
		return nil
	}
	entries, err := os.ReadDir(root)
	if err != nil {
		// Listing WindowsApps takes administrator rights; the app's own
		// package folder is still known.
		return []string{filepath.Dir(program)}
	}
	var folders []string
	for _, entry := range entries {
		other, ok := parsePackageFolder(entry.Name())
		if entry.IsDir() && ok && other.publisherID == pkg.publisherID && other.vendor() == pkg.vendor() {
			folders = append(folders, filepath.Join(root, entry.Name()))
		}
	}
	return folders
}

func walkExecutables(root string, add func(string)) {
	root = filepath.Clean(root)
	baseDepth := strings.Count(root, `\`)
	_ = filepath.WalkDir(root, func(path string, entry fs.DirEntry, err error) error {
		if err != nil {
			if entry != nil && entry.IsDir() {
				return filepath.SkipDir
			}
			return nil
		}
		if entry.IsDir() {
			if strings.Count(path, `\`)-baseDepth > 5 {
				return filepath.SkipDir
			}
			return nil
		}
		if strings.EqualFold(filepath.Ext(path), ".exe") {
			add(path)
		}
		return nil
	})
}

func coreElevated() bool {
	return windows.GetCurrentProcessToken().IsElevated()
}

// --- Time zone -------------------------------------------------------------------------

// Windows keeps one time zone for the whole system. tzutil changes it with
// the rights every user has (SeTimeZonePrivilege), no administrator needed.

// tzutil is called by its full path: the Core runs inside the helper service,
// whose PATH need not hold System32.
func tzutil() string {
	root := os.Getenv("SystemRoot")
	if root == "" {
		root = `C:\Windows`
	}
	return filepath.Join(root, "System32", "tzutil.exe")
}

func currentTimeZone() (string, error) {
	output, err := hiddenCommand(tzutil(), "/g").Output()
	if err != nil {
		return "", err
	}
	return strings.TrimSpace(string(output)), nil
}

var timeZoneID = regexp.MustCompile(`^[A-Za-z0-9 ().+\-]+$`)

// setTimeZone changes the zone and reads it back: tzutil may answer success
// while Windows keeps the old one, and its own message tells why it failed.
func setTimeZone(id string) error {
	id = strings.TrimSpace(id)
	if !timeZoneID.MatchString(id) {
		return errBadTimeZone
	}
	output, err := hiddenCommand(tzutil(), "/s", id).CombinedOutput()
	if err != nil {
		message := strings.TrimSpace(string(output))
		log.Warnln("[AppRouting] tzutil /s %q: %v %s", id, err, message)
		if message != "" {
			return fmt.Errorf("tzutil: %s", message)
		}
		return fmt.Errorf("tzutil: %w", err)
	}
	now, err := currentTimeZone()
	if err != nil {
		return err
	}
	// tzutil /g adds _dstoff when daylight saving is turned off.
	if !strings.EqualFold(strings.TrimSuffix(now, "_dstoff"), id) {
		return fmt.Errorf("Windows kept %q", now)
	}
	return nil
}

// autoTimeZone tells whether Windows sets the time zone by location
// («Set time zone automatically»), which puts the old zone back.
func autoTimeZone() bool {
	key, err := registry.OpenKey(registry.LOCAL_MACHINE, `SYSTEM\CurrentControlSet\Services\tzautoupdate`, registry.QUERY_VALUE)
	if err != nil {
		return false
	}
	defer key.Close()
	start, _, err := key.GetIntegerValue("Start")
	return err == nil && start == 3
}

func hiddenCommand(name string, args ...string) *exec.Cmd {
	cmd := exec.Command(name, args...)
	cmd.SysProcAttr = &syscall.SysProcAttr{HideWindow: true, CreationFlags: windows.CREATE_NO_WINDOW}
	return cmd
}
