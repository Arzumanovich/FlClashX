//go:build ios

package core

import (
	"core/platform"
	"sync"
	"syscall"

	"github.com/metacubex/mihomo/component/dialer"
)

var installHooksOnce sync.Once

// A packet tunnel provider's own sockets never enter its tunnel, so iOS has
// nothing to protect, and it hands out no per-app uid either: only the
// descriptor-pressure guard Android uses carries over.
func installHooks() {
	installHooksOnce.Do(func() {
		dialer.DefaultSocketHook = func(network, address string, conn syscall.RawConn) error {
			if platform.ShouldBlockConnection() {
				return errBlocked
			}
			return nil
		}
	})
}

// mihomo keeps a host-supplied resolver list only in its Android cmfa build;
// on iOS its system client resolves through the OS, so the update only
// clears the caches handleUpdateDns resets around this call.
func updateSystemDNS([]string) {}
