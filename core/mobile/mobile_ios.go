//go:build ios

package mobile

import (
	"core"

	"golang.org/x/sys/unix"
)

const utunControlName = "com.apple.net.utun_control"

// GetTunnelFileDescriptor finds the utun socket NEPacketTunnelProvider opened
// in this process: the one whose kernel control is utun's. NEPacketTunnelFlow
// has no public accessor for it.
func GetTunnelFileDescriptor() int32 {
	ctlInfo := &unix.CtlInfo{}
	copy(ctlInfo.Name[:], utunControlName)
	for fd := 0; fd < 1024; fd++ {
		addr, err := unix.Getpeername(fd)
		if err != nil {
			continue
		}
		ctl, ok := addr.(*unix.SockaddrCtl)
		if !ok {
			continue
		}
		if ctlInfo.Id == 0 {
			if err := unix.IoctlCtlInfo(fd, ctlInfo); err != nil {
				continue
			}
		}
		if ctl.ID == ctlInfo.Id {
			return int32(fd)
		}
	}
	return -1
}

// iOS has no socket to protect and no per-app uid, so the extension starts
// the TUN without a host callback object.
type noHostCallbacks struct{}

func (noHostCallbacks) Protect(int) bool { return true }

func (noHostCallbacks) ResolveUid(int, string, string) int { return -1 }

func (noHostCallbacks) ResolvePackage(int) string { return "" }

// StartIOSTun hands the core a copy of the packet tunnel provider's utun
// descriptor. The core closes the descriptor it is given, and the provider's
// own must stay open: NetworkExtension still owns that number.
func StartIOSTun(fd int32, stack, address, dns, options string) bool {
	owned, err := unix.Dup(int(fd))
	if err != nil {
		return false
	}
	return core.StartTun(noHostCallbacks{}, owned, stack, address, dns, options)
}

// ConnectionHosts lists the open connections as "id<TAB>host" lines, for the
// extension's daily summary.
func ConnectionHosts() string {
	return core.ConnectionHosts()
}

// StartFileLog keeps the core's log, and what the Go runtime prints when it
// dies, in files next to path; the iOS test builds share them from the app.
func StartFileLog(path string) bool {
	return core.StartFileLog(path)
}

// StopFileLog stops the core's file log.
func StopFileLog() {
	core.StopFileLog()
}

// SetCompactRules makes the core run domain and IP-CIDR rule sets as mrs and
// GEOSITE/GEOIP rules as per-category mrs sets: the packet tunnel's mode.
func SetCompactRules(on bool) {
	core.SetCompactRules(on)
}

// FreeMemory returns the Go heap's free pages to the system.
func FreeMemory() {
	core.FreeMemory()
}

// SetRuleUpdatesPaused holds rule set updates while the tunnel's memory is high.
func SetRuleUpdatesPaused(paused bool) {
	core.SetRuleUpdatesPaused(paused)
}
