//go:build windows

package core

import (
	"encoding/binary"
	"errors"
	"net/netip"
	"os"
	"path/filepath"
	"regexp"
	"strings"
	"sync"
	"time"
	"unsafe"

	"github.com/metacubex/mihomo/component/process"
	C "github.com/metacubex/mihomo/constant"
	"golang.org/x/sys/windows"
)

// mihomo finds a connection's executable but not its process, and rules see
// only that executable. The resolver below runs right after mihomo's lookup
// (process.DefaultPackageNameResolver, which mihomo consults on every
// platform), finds the socket's owning process again, and walks up the tree:
// when the process or one of its ancestors is a chosen app, or the executable
// sits in a chosen app's folder, it answers with that app's name and the
// gate's PROCESS-NAME rule matches it.

var errNotAppRouted = errors.New("not a routed app")

func installAppRoutingResolver(enabled bool) {
	if enabled {
		process.DefaultPackageNameResolver = resolveRoutedApp
	} else {
		process.DefaultPackageNameResolver = nil
	}
}

func resolveRoutedApp(metadata *C.Metadata) (string, error) {
	apps, enabled := appRoutes()
	if !enabled {
		return "", errNotAppRouted
	}
	if name, reason, ok := matchAppPath(apps, metadata.ProcessPath); ok {
		recordAppRoutingMatch(name, metadata.ProcessPath, reason)
		return name, nil
	}
	related := relatedProcessesOn()
	if related {
		if name, ok := relatedPackage(apps, metadata.ProcessPath); ok {
			recordAppRoutingMatch(name, metadata.ProcessPath, appMatchPackage)
			return name, nil
		}
	}
	pid, ok := socketOwner(metadata.NetWork.String(), metadata.SrcIP, metadata.SrcPort)
	if !ok {
		return "", errNotAppRouted
	}
	if related {
		if name, ok := trackedApp(pid); ok {
			recordAppRoutingMatch(name, metadata.ProcessPath, appMatchChild)
			return name, nil
		}
	}
	name, err := routedAncestor(apps, pid)
	if err == nil {
		recordAppRoutingMatch(name, metadata.ProcessPath, appMatchChild)
	}
	return name, err
}

func matchAppPath(apps []appRoute, path string) (string, string, bool) {
	if path == "" {
		return "", "", false
	}
	lower := strings.ToLower(filepath.Clean(path))
	base := filepath.Base(path)
	stable := ""
	for _, app := range apps {
		if app.stable != "" && stable == "" {
			stable = stableAppPath(path)
		}
		switch {
		case app.path != "" && lower == app.path:
			return app.name, appMatchSelf, true
		case app.stable != "" && stable == app.stable:
			return app.name, appMatchSelf, true
		case app.path == "" && strings.EqualFold(base, app.name):
			return app.name, appMatchSelf, true
		case app.folder != "" && strings.HasPrefix(lower, app.folder+`\`):
			return app.name, appMatchFolder, true
		}
	}
	for _, app := range apps {
		if app.publisher != "" && strings.Contains(strings.ToLower(companyOf(path)), app.publisher) {
			return app.name, appMatchPublisher, true
		}
	}
	return "", "", false
}

// --- Publishers ---------------------------------------------------------------

var companies sync.Map // lower-case path -> company name

// companyOf is the CompanyName in an executable's version resource: what
// Explorer shows as its publisher. Read once per path.
func companyOf(path string) string {
	key := strings.ToLower(path)
	if company, ok := companies.Load(key); ok {
		return company.(string)
	}
	company := readCompany(path)
	companies.Store(key, company)
	return company
}

func readCompany(path string) string {
	return versionStrings(path, "CompanyName")["CompanyName"]
}

// Deep enough for launcher → app → helper → renderer chains.
const maxAncestry = 16

func routedAncestor(apps []appRoute, pid uint32) (string, error) {
	parents := processParents()
	child, ok := processInfoOf(pid)
	if !ok || isStandaloneProgram(child.path) {
		return "", errNotAppRouted
	}
	visited := map[uint32]bool{pid: true}
	for depth := 0; depth < maxAncestry; depth++ {
		parent, ok := parents[pid]
		if !ok || parent <= 4 || visited[parent] {
			break
		}
		visited[parent] = true
		info, ok := processInfoOf(parent)
		// A parent that started after its child is a reused PID: the real
		// parent has exited, and the chain ends here.
		if !ok || (!info.created.IsZero() && !child.created.IsZero() && info.created.After(child.created)) {
			break
		}
		if name, _, ok := matchAppPath(apps, info.path); ok {
			return name, nil
		}
		if isStandaloneProgram(info.path) {
			break
		}
		pid, child = parent, info
	}
	return "", errNotAppRouted
}

// Programs an app starts through the shell rather than as its helpers: a
// link opened from Telegram starts the browser as Telegram's child when it
// was not running. They go their own way unless chosen themselves. WebView2
// is not here: apps embed it as their own renderer.
var standalonePrograms = map[string]bool{
	"explorer.exe": true, "brave.exe": true, "chrome.exe": true,
	"msedge.exe": true, "firefox.exe": true, "opera.exe": true,
	"browser.exe": true, "vivaldi.exe": true, "iexplore.exe": true,
	"librewolf.exe": true, "waterfox.exe": true, "thorium.exe": true,
	"arc.exe": true, "floorp.exe": true, "zen.exe": true,
	"chromium.exe": true, "yandex.exe": true,
}

func isStandaloneProgram(path string) bool {
	return path != "" && standalonePrograms[strings.ToLower(filepath.Base(path))]
}

// helperFolder is the folder whose executables count as the app's own. An
// app's folder ends at its versioned subfolder (Discord's app-1.0.9180 keeps
// Update.exe one level up), and folders shared by unrelated programs never
// count.
func helperFolder(path string) string {
	if path == "" {
		return ""
	}
	dir := filepath.Dir(path)
	if versionedFolder.MatchString(filepath.Base(dir)) {
		dir = filepath.Dir(dir)
	}
	dir = strings.ToLower(filepath.Clean(dir))
	if dir == strings.ToLower(filepath.VolumeName(dir))+`\` || isSharedFolder(dir) {
		return ""
	}
	return dir
}

var versionedFolder = regexp.MustCompile(`(?i)^(app-)?v?\d+(\.\d+)+$`)

func isSharedFolder(dir string) bool {
	home := os.Getenv("USERPROFILE")
	shared := []string{
		os.Getenv("ProgramFiles"),
		os.Getenv("ProgramFiles(x86)"),
		os.Getenv("ProgramData"),
		os.Getenv("LOCALAPPDATA"),
		os.Getenv("APPDATA"),
		filepath.Join(os.Getenv("LOCALAPPDATA"), "Programs"),
		filepath.Join(os.Getenv("LOCALAPPDATA"), "Temp"),
		home,
		filepath.Join(home, "Desktop"),
		filepath.Join(home, "Downloads"),
		filepath.Join(home, "Documents"),
	}
	for _, folder := range shared {
		if folder != "" && dir == strings.ToLower(filepath.Clean(folder)) {
			return true
		}
	}
	// Everything under Windows belongs to the system, not to one app.
	if root := os.Getenv("SystemRoot"); root != "" {
		root = strings.ToLower(filepath.Clean(root))
		if dir == root || strings.HasPrefix(dir, root+`\`) {
			return true
		}
	}
	return false
}

// --- Process tree -----------------------------------------------------------

type processInfo struct {
	path    string
	created time.Time
	read    time.Time
}

const processCacheTTL = 2 * time.Second

var processCache struct {
	sync.Mutex
	parents     map[uint32]uint32
	parentsRead time.Time
	infos       map[uint32]processInfo
}

// processParents is a snapshot of every process's parent, at most
// processCacheTTL old: a connection burst should not snapshot per connection.
func processParents() map[uint32]uint32 {
	processCache.Lock()
	defer processCache.Unlock()
	if processCache.parents != nil && time.Since(processCache.parentsRead) < processCacheTTL {
		return processCache.parents
	}
	parents := map[uint32]uint32{}
	snapshot, err := windows.CreateToolhelp32Snapshot(windows.TH32CS_SNAPPROCESS, 0)
	if err == nil {
		defer windows.CloseHandle(snapshot)
		var entry windows.ProcessEntry32
		entry.Size = uint32(unsafe.Sizeof(entry))
		for err = windows.Process32First(snapshot, &entry); err == nil; err = windows.Process32Next(snapshot, &entry) {
			parents[entry.ProcessID] = entry.ParentProcessID
		}
	}
	processCache.parents = parents
	processCache.parentsRead = time.Now()
	return parents
}

func processInfoOf(pid uint32) (processInfo, bool) {
	processCache.Lock()
	if processCache.infos == nil {
		processCache.infos = map[uint32]processInfo{}
	}
	if info, ok := processCache.infos[pid]; ok && time.Since(info.read) < processCacheTTL {
		processCache.Unlock()
		return info, true
	}
	processCache.Unlock()

	handle, err := windows.OpenProcess(windows.PROCESS_QUERY_LIMITED_INFORMATION, false, pid)
	if err != nil {
		return processInfo{}, false
	}
	defer windows.CloseHandle(handle)
	buf := make([]uint16, windows.MAX_LONG_PATH)
	size := uint32(len(buf))
	if err := windows.QueryFullProcessImageName(handle, 0, &buf[0], &size); err != nil {
		return processInfo{}, false
	}
	info := processInfo{path: windows.UTF16ToString(buf[:size]), read: time.Now()}
	var creation, exit, kernel, user windows.Filetime
	if windows.GetProcessTimes(handle, &creation, &exit, &kernel, &user) == nil {
		info.created = time.Unix(0, creation.Nanoseconds())
	}

	processCache.Lock()
	if len(processCache.infos) > 4096 {
		processCache.infos = map[uint32]processInfo{}
	}
	processCache.infos[pid] = info
	processCache.Unlock()
	return info, true
}

// --- Socket owner -----------------------------------------------------------

var (
	iphlpapi                = windows.NewLazySystemDLL("iphlpapi.dll")
	procGetExtendedTcpTable = iphlpapi.NewProc("GetExtendedTcpTable")
	procGetExtendedUdpTable = iphlpapi.NewProc("GetExtendedUdpTable")
)

const (
	tcpTableOwnerPidAll = 5
	udpTableOwnerPid    = 1
)

// socketOwner finds the process that owns the local end of a connection the
// way mihomo does (the IP helper's owner tables), which mihomo keeps to itself.
func socketOwner(network string, ip netip.Addr, port uint16) (uint32, bool) {
	ip = ip.Unmap()
	family := uint32(windows.AF_INET)
	if ip.Is6() {
		family = windows.AF_INET6
	}
	var proc *windows.LazyProc
	var class uint32
	var rowSize, addrOffset, portOffset, pidOffset int
	switch {
	case network == "tcp" && family == windows.AF_INET:
		// MIB_TCPROW_OWNER_PID: state, local addr, local port, remote addr,
		// remote port, pid.
		proc, class, rowSize, addrOffset, portOffset, pidOffset = procGetExtendedTcpTable, tcpTableOwnerPidAll, 24, 4, 8, 20
	case network == "tcp":
		// MIB_TCP6ROW_OWNER_PID: local addr[16], scope, local port,
		// remote addr[16], scope, remote port, state, pid.
		proc, class, rowSize, addrOffset, portOffset, pidOffset = procGetExtendedTcpTable, tcpTableOwnerPidAll, 56, 0, 20, 52
	case network == "udp" && family == windows.AF_INET:
		// MIB_UDPROW_OWNER_PID: local addr, local port, pid.
		proc, class, rowSize, addrOffset, portOffset, pidOffset = procGetExtendedUdpTable, udpTableOwnerPid, 12, 0, 4, 8
	case network == "udp":
		// MIB_UDP6ROW_OWNER_PID: local addr[16], scope, local port, pid.
		proc, class, rowSize, addrOffset, portOffset, pidOffset = procGetExtendedUdpTable, udpTableOwnerPid, 28, 0, 20, 24
	default:
		return 0, false
	}
	table, ok := ownerTable(proc, family, class)
	if !ok || len(table) < 4 {
		return 0, false
	}
	count := int(binary.LittleEndian.Uint32(table))
	addrSize := 4
	if family == windows.AF_INET6 {
		addrSize = 16
	}
	var fallback uint32
	for index := 0; index < count; index++ {
		row := 4 + index*rowSize
		if row+rowSize > len(table) {
			break
		}
		// The port is in network order in the low half of its DWORD.
		if uint16(table[row+portOffset])<<8|uint16(table[row+portOffset+1]) != port {
			continue
		}
		pid := binary.LittleEndian.Uint32(table[row+pidOffset:])
		local, _ := netip.AddrFromSlice(table[row+addrOffset : row+addrOffset+addrSize])
		if local == ip {
			return pid, true
		}
		// A UDP socket bound to the wildcard address owns the port for every
		// local address.
		if local.IsUnspecified() && fallback == 0 {
			fallback = pid
		}
	}
	return fallback, fallback != 0
}

func ownerTable(proc *windows.LazyProc, family, class uint32) ([]byte, bool) {
	if proc.Find() != nil {
		return nil, false
	}
	var size uint32
	for attempt := 0; attempt < 4; attempt++ {
		var buf []byte
		var ptr uintptr
		if size > 0 {
			buf = make([]byte, size)
			ptr = uintptr(unsafe.Pointer(&buf[0]))
		}
		r, _, _ := proc.Call(ptr, uintptr(unsafe.Pointer(&size)), 0, uintptr(family), uintptr(class), 0)
		switch r {
		case 0:
			return buf, buf != nil
		case uintptr(windows.ERROR_INSUFFICIENT_BUFFER):
			// The table grew between the size query and the read.
			size += 4096
			continue
		default:
			return nil, false
		}
	}
	return nil, false
}
