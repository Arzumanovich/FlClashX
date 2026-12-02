package core

import (
	"context"
	"errors"
	"net/netip"
	"testing"
	"time"

	"github.com/metacubex/mihomo/adapter"
	"github.com/metacubex/mihomo/adapter/outbound"
	C "github.com/metacubex/mihomo/constant"
)

type recordingDirect struct {
	C.ProxyAdapter
	dialed []string
	fail   bool
}

func (r *recordingDirect) DialContext(_ context.Context, metadata *C.Metadata) (C.Conn, error) {
	r.dialed = append(r.dialed, metadata.RemoteAddress())
	if r.fail && metadata.Host == "" {
		return nil, errors.New("refused")
	}
	return nil, nil
}

func TestAppRoutingDirectPinsOneAddressPerName(t *testing.T) {
	appRouting.Lock()
	enabled := appRouting.enabled
	appRouting.enabled = true
	appRouting.Unlock()
	t.Cleanup(func() {
		appRouting.Lock()
		appRouting.enabled = enabled
		appRouting.Unlock()
	})

	host := "ftp.example.test"
	addr := netip.MustParseAddr("203.0.113.7")
	directPins.Lock()
	directPins.byHost[host] = directPin{addr: addr, expires: time.Now().Add(time.Minute)}
	directPins.Unlock()

	inner := &recordingDirect{ProxyAdapter: outbound.NewDirect()}
	direct := &pinnedDirect{ProxyAdapter: inner}
	for _, port := range []uint16{21, 50123} {
		metadata := &C.Metadata{NetWork: C.TCP, Host: host, DstPort: port, DNSMode: C.DNSFakeIP}
		if _, err := direct.DialContext(context.Background(), metadata); err != nil {
			t.Fatal(err)
		}
		if metadata.Host != host {
			t.Fatal("the tracked metadata keeps its host")
		}
	}
	if inner.dialed[0] != "203.0.113.7:21" || inner.dialed[1] != "203.0.113.7:50123" {
		t.Fatalf("dialed %v", inner.dialed)
	}

	// A plain connection by address is left alone.
	inner.dialed = nil
	_, _ = direct.DialContext(context.Background(), &C.Metadata{NetWork: C.TCP, DstIP: addr, DstPort: 443})
	if inner.dialed[0] != "203.0.113.7:443" {
		t.Fatalf("dialed %v", inner.dialed)
	}

	// A pinned address that fails is forgotten and the name dialed as usual.
	inner.dialed, inner.fail = nil, true
	_, _ = direct.DialContext(context.Background(), &C.Metadata{NetWork: C.TCP, Host: host, DstPort: 21, DNSMode: C.DNSFakeIP})
	if len(inner.dialed) != 2 || inner.dialed[1] != host+":21" {
		t.Fatalf("dialed %v", inner.dialed)
	}
	directPins.Lock()
	_, kept := directPins.byHost[host]
	directPins.Unlock()
	if kept {
		t.Fatal("the failed pin stays")
	}
}

func TestAppRoutingDirectPinPrefersIPv4(t *testing.T) {
	got := pickPin([]netip.Addr{netip.MustParseAddr("2001:db8::1"), netip.MustParseAddr("198.51.100.2")})
	if got.String() != "198.51.100.2" {
		t.Fatal(got)
	}
	if got := pickPin([]netip.Addr{netip.MustParseAddr("2001:db8::1")}); got.String() != "2001:db8::1" {
		t.Fatal(got)
	}
}

func TestAppRoutingPinDirectKeepsTheName(t *testing.T) {
	proxies := map[string]C.Proxy{"DIRECT": adapter.NewProxy(outbound.NewDirect())}
	pinDirect(proxies)
	if proxies["DIRECT"].Name() != "DIRECT" || proxies["DIRECT"].Type() != C.Direct {
		t.Fatal(proxies["DIRECT"].Name(), proxies["DIRECT"].Type())
	}
	if _, ok := proxies["DIRECT"].Adapter().(*pinnedDirect); !ok {
		t.Fatal("not wrapped")
	}
}
