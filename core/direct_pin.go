package core

import (
	"context"
	"net/netip"
	"sync"
	"time"

	"github.com/metacubex/mihomo/adapter"
	"github.com/metacubex/mihomo/component/resolver"
	C "github.com/metacubex/mihomo/constant"
)

// A program that goes DIRECT under fake-ip reaches the Core with a fake
// address, which the Core turns back into the host name and dials again for
// every connection. With tcp-concurrent and IPv6 that dial races every
// address of the name, so two connections of one program can come out of
// different addresses: FTP's control and data connections then reach the
// server from IPv4 and IPv6, or reach two machines behind one name, and the
// server drops the data connection (FileZilla: «GnuTLS -110 ... ECONNABORTED»).
// While app routing is on, DIRECT keeps one address per name for a while, the
// way the program itself would have without the VPN.

const directPinTTL = 10 * time.Minute

type directPin struct {
	addr    netip.Addr
	expires time.Time
}

var directPins = struct {
	sync.Mutex
	byHost map[string]directPin
}{byHost: map[string]directPin{}}

type pinnedDirect struct {
	C.ProxyAdapter
}

// pinDirect wraps the config's DIRECT; groups keep the original, rules and
// the tunnel's fallbacks look DIRECT up by name and get this one.
func pinDirect(proxies map[string]C.Proxy) {
	direct, ok := proxies["DIRECT"]
	if !ok || direct.Type() != C.Direct {
		return
	}
	proxies["DIRECT"] = adapter.NewProxy(&pinnedDirect{ProxyAdapter: direct.Adapter()})
}

func directPinOn(metadata *C.Metadata) bool {
	if metadata.Host == "" || (metadata.DNSMode != C.DNSFakeIP && metadata.DNSMode != C.DNSMapping) {
		return false
	}
	_, enabled := appRoutes()
	return enabled
}

func (d *pinnedDirect) DialContext(ctx context.Context, metadata *C.Metadata) (C.Conn, error) {
	if !directPinOn(metadata) {
		return d.ProxyAdapter.DialContext(ctx, metadata)
	}
	addr, ok := pinnedAddr(ctx, metadata.Host)
	if !ok {
		return d.ProxyAdapter.DialContext(ctx, metadata)
	}
	pinned := *metadata
	pinned.Host = ""
	pinned.DstIP = addr
	conn, err := d.ProxyAdapter.DialContext(ctx, &pinned)
	if err == nil {
		return conn, nil
	}
	// The address stopped answering: forget it and let the usual dial pick.
	forgetPin(metadata.Host, addr)
	return d.ProxyAdapter.DialContext(ctx, metadata)
}

func pinnedAddr(ctx context.Context, host string) (netip.Addr, bool) {
	now := time.Now()
	directPins.Lock()
	pin, ok := directPins.byHost[host]
	if ok && now.Before(pin.expires) {
		pin.expires = now.Add(directPinTTL)
		directPins.byHost[host] = pin
		directPins.Unlock()
		return pin.addr, true
	}
	directPins.Unlock()

	addrs, err := resolver.LookupIPWithResolver(ctx, host, resolver.DirectHostResolver)
	if err != nil || len(addrs) == 0 {
		return netip.Addr{}, false
	}
	addr := pickPin(addrs)
	directPins.Lock()
	defer directPins.Unlock()
	if len(directPins.byHost) > 4096 {
		for key, old := range directPins.byHost {
			if now.After(old.expires) {
				delete(directPins.byHost, key)
			}
		}
	}
	// Another connection may have pinned the name meanwhile; keep its pick.
	if pin, ok := directPins.byHost[host]; ok && now.Before(pin.expires) {
		return pin.addr, true
	}
	directPins.byHost[host] = directPin{addr: addr, expires: now.Add(directPinTTL)}
	return addr, true
}

// pickPin takes the first IPv4 address, as most programs do: an IPv6 one only
// when the name has nothing else.
func pickPin(addrs []netip.Addr) netip.Addr {
	for _, addr := range addrs {
		if addr.Unmap().Is4() {
			return addr.Unmap()
		}
	}
	return addrs[0]
}

func forgetPin(host string, addr netip.Addr) {
	directPins.Lock()
	defer directPins.Unlock()
	if pin, ok := directPins.byHost[host]; ok && pin.addr == addr {
		delete(directPins.byHost, host)
	}
}
