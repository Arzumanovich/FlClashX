package core

import (
	"context"
	"crypto/rand"
	"encoding/binary"
	"encoding/json"
	"errors"
	"net"
	"net/netip"
	"strings"
	"time"

	"github.com/metacubex/mihomo/component/resolver"
	"github.com/metacubex/mihomo/constant"
)

// The extra tools of Windows app routing reach the Core through one method,
// appRoutingTool, as {action, args}: the route a chosen app takes now, a
// STUN check through it, the chosen apps that run, the kill switch's program
// list, the time zone. Each answers JSON-shaped data or an error string.

type AppRoutingToolParams struct {
	Action string          `json:"action"`
	Args   json.RawMessage `json:"args"`
}

type appRoutingToolResult struct {
	Data  any    `json:"data"`
	Error string `json:"error,omitempty"`
}

func handleAppRoutingTool(params AppRoutingToolParams) appRoutingToolResult {
	data, err := runAppRoutingTool(params.Action, params.Args)
	if err != nil {
		return appRoutingToolResult{Error: err.Error()}
	}
	return appRoutingToolResult{Data: data}
}

func decodeToolArgs[T any](raw json.RawMessage) (T, error) {
	var args T
	if len(raw) == 0 || string(raw) == "null" {
		return args, nil
	}
	err := json.Unmarshal(raw, &args)
	return args, err
}

type appToolArgs struct {
	App   string   `json:"app"`
	Paths []string `json:"paths"`
}

func runAppRoutingTool(action string, raw json.RawMessage) (any, error) {
	switch action {
	case "route":
		args, err := decodeToolArgs[appToolArgs](raw)
		if err != nil {
			return nil, err
		}
		return appRouteNow(args.App)
	case "stun":
		args, err := decodeToolArgs[appToolArgs](raw)
		if err != nil {
			return nil, err
		}
		return stunThrough(args.App)
	case "running":
		return routedRunning(), nil
	case "kill":
		args, err := decodeToolArgs[appToolArgs](raw)
		if err != nil {
			return nil, err
		}
		return killPrograms(args.Paths), nil
	case "killSwitchPrograms":
		args, err := decodeToolArgs[killSwitchExpandArgs](raw)
		if err != nil {
			return nil, err
		}
		return killSwitchPrograms(args), nil
	case "elevated":
		return coreElevated(), nil
	case "timeZone":
		return currentTimeZone()
	case "timeZoneAuto":
		return autoTimeZone(), nil
	case "describe":
		args, err := decodeToolArgs[appToolArgs](raw)
		if err != nil {
			return nil, err
		}
		return describePrograms(args.Paths), nil
	case "setTimeZone":
		args, err := decodeToolArgs[struct {
			ID string `json:"id"`
		}](raw)
		if err != nil {
			return nil, err
		}
		return true, setTimeZone(args.ID)
	case "dnsMode":
		if currentConfig == nil {
			return "", nil
		}
		return currentConfig.DNS.EnhancedMode.String(), nil
	}
	return nil, errors.New("unknown action " + action)
}

type killSwitchExpandArgs struct {
	Programs   []string `json:"programs"`
	Folders    []string `json:"folders"`
	Publishers []string `json:"publishers"`
	// Every executable in each program's own folder, the processes the
	// chosen apps started, and the Store packages of the same publisher.
	Expand bool `json:"expand"`
}

// --- The route a chosen app takes ---------------------------------------------

// Where the chosen apps' checks go: a neutral host the profile routes like
// any foreign site.
const appRouteProbeHost = "ipinfo.io:443"

type AppRouteNow struct {
	Proxy  string `json:"proxy"`
	Node   string `json:"node"`
	Direct bool   `json:"direct"`
}

func appMetadata(app string, network constant.NetWork, address string) (*constant.Metadata, error) {
	route, ok := newAppRoute(app)
	if !ok {
		return nil, errors.New("unknown app")
	}
	metadata, err := probeMetadata(address)
	if err != nil {
		return nil, err
	}
	metadata.NetWork = network
	metadata.Process = route.name
	if strings.ContainsAny(app, `\/`) {
		metadata.ProcessPath = app
	}
	return metadata, nil
}

func appRouteNow(app string) (*AppRouteNow, error) {
	metadata, err := appMetadata(app, constant.TCP, appRouteProbeHost)
	if err != nil {
		return nil, err
	}
	proxy, err := resolveRoute(metadata)
	if err != nil {
		return nil, err
	}
	if proxy == nil {
		return nil, errors.New("the route cannot be followed")
	}
	node := leafName(proxy, metadata)
	return &AppRouteNow{
		Proxy:  proxy.Name(),
		Node:   node,
		Direct: proxy.Type() == constant.Direct || node == "DIRECT",
	}, nil
}

// leafName is the node a route ends at, by its name: groups unwrapped to the
// member they pick now.
func leafName(proxy constant.Proxy, metadata *constant.Metadata) string {
	name := proxy.Name()
	for hop := proxy.Unwrap(metadata, false); hop != nil; hop = hop.Unwrap(metadata, false) {
		name = hop.Name()
	}
	return name
}

// --- STUN through the app's route -----------------------------------------------

const (
	stunServer       = "stun.l.google.com:19302"
	stunMagicCookie  = 0x2112A442
	stunTimeout      = 6 * time.Second
	stunBindingReq   = 0x0001
	stunBindingResp  = 0x0101
	stunXorMapped    = 0x0020
	stunMapped       = 0x0001
	stunHeaderLength = 20
)

type StunCheck struct {
	Proxy string `json:"proxy"`
	IP    string `json:"ip"`
}

// stunThrough asks a STUN server, over UDP and the route the app's own UDP
// takes, which address it sees: what a WebRTC call would reveal.
func stunThrough(app string) (*StunCheck, error) {
	metadata, err := appMetadata(app, constant.UDP, stunServer)
	if err != nil {
		return nil, err
	}
	ctx, cancel := context.WithTimeout(context.Background(), stunTimeout)
	defer cancel()
	ip, err := resolver.ResolveIPv4(ctx, metadata.Host)
	if err != nil {
		return nil, err
	}
	metadata.DstIP = ip
	proxy, err := resolveRoute(metadata)
	if err != nil {
		return nil, err
	}
	if proxy == nil {
		return nil, errors.New("the route cannot be followed")
	}
	check := &StunCheck{Proxy: proxy.Name()}
	conn, err := proxy.ListenPacketContext(ctx, metadata)
	if err != nil {
		return check, err
	}
	defer conn.Close()
	if err := conn.ResolveUDP(ctx, metadata); err != nil {
		return check, err
	}
	request := make([]byte, stunHeaderLength)
	binary.BigEndian.PutUint16(request[0:], stunBindingReq)
	binary.BigEndian.PutUint32(request[4:], stunMagicCookie)
	if _, err := rand.Read(request[8:20]); err != nil {
		return check, err
	}
	_ = conn.SetDeadline(time.Now().Add(stunTimeout))
	target := metadata.UDPAddr()
	buf := make([]byte, 1500)
	// UDP may drop the first try.
	for attempt := 0; attempt < 3; attempt++ {
		if _, err := conn.WriteTo(request, target); err != nil {
			return check, err
		}
		_ = conn.SetReadDeadline(time.Now().Add(stunTimeout / 3))
		n, _, err := conn.ReadFrom(buf)
		if err != nil {
			var timeout net.Error
			if errors.As(err, &timeout) && timeout.Timeout() {
				continue
			}
			return check, err
		}
		if addr, ok := parseStunResponse(buf[:n], request[8:20]); ok {
			check.IP = addr.String()
			return check, nil
		}
	}
	return check, errors.New("no STUN answer")
}

func parseStunResponse(packet []byte, transaction []byte) (netip.Addr, bool) {
	if len(packet) < stunHeaderLength ||
		binary.BigEndian.Uint16(packet[0:]) != stunBindingResp ||
		binary.BigEndian.Uint32(packet[4:]) != stunMagicCookie ||
		string(packet[8:20]) != string(transaction) {
		return netip.Addr{}, false
	}
	length := int(binary.BigEndian.Uint16(packet[2:]))
	body := packet[stunHeaderLength:]
	if length < len(body) {
		body = body[:length]
	}
	var mapped netip.Addr
	for len(body) >= 4 {
		kind := binary.BigEndian.Uint16(body[0:])
		size := int(binary.BigEndian.Uint16(body[2:]))
		if 4+size > len(body) {
			break
		}
		value := body[4 : 4+size]
		if (kind == stunXorMapped || kind == stunMapped) && len(value) >= 8 {
			family := value[1]
			raw := append([]byte{}, value[4:]...)
			if kind == stunXorMapped {
				cookie := make([]byte, 4)
				binary.BigEndian.PutUint32(cookie, stunMagicCookie)
				key := append(cookie, transaction...)
				for i := range raw {
					raw[i] ^= key[i%len(key)]
				}
			}
			switch {
			case family == 0x01 && len(raw) >= 4:
				addr := netip.AddrFrom4([4]byte(raw[:4]))
				if kind == stunXorMapped {
					return addr, true
				}
				mapped = addr
			case family == 0x02 && len(raw) >= 16:
				addr := netip.AddrFrom16([16]byte(raw[:16]))
				if kind == stunXorMapped {
					return addr, true
				}
				mapped = addr
			}
		}
		// Attributes are padded to four bytes.
		body = body[4+(size+3)/4*4:]
	}
	return mapped, mapped.IsValid()
}

// --- Rule lists ----------------------------------------------------------------

// Public DNS-over-HTTPS and DNS-over-TLS endpoints: an app that resolves
// through one of them asks a resolver the Core does not control. Refused, the
// app falls back to the system resolver, which the Core answers. The
// addresses are matched only on the DoH and DoT ports, so plain DNS to them
// (which TUN hijacks anyway) is untouched.
var dohConditions = func() []string {
	domains := []string{
		"dns.google", "dns.google.com", "cloudflare-dns.com", "one.one.one.one",
		"dns.quad9.net", "doh.opendns.com", "dns.adguard-dns.com",
		"dns.adguard.com", "dns.nextdns.io", "doh.cleanbrowsing.org",
		"dns.yandex.net", "doh.dns.sb", "dns0.eu", "dns.mullvad.net",
		"doh.mullvad.net", "dns.controld.com", "doh.libredns.gr",
	}
	addresses := []string{
		"8.8.8.8/32", "8.8.4.4/32", "1.1.1.1/32", "1.0.0.1/32", "9.9.9.9/32",
		"149.112.112.112/32", "208.67.222.222/32", "208.67.220.220/32",
		"94.140.14.14/32", "94.140.15.15/32", "77.88.8.8/32", "77.88.8.1/32",
		"185.222.222.222/32", "45.90.28.0/24", "45.90.30.0/24",
	}
	addresses6 := []string{
		"2001:4860:4860::8888/128", "2001:4860:4860::8844/128",
		"2606:4700:4700::1111/128", "2606:4700:4700::1001/128",
		"2620:fe::fe/128", "2620:fe::9/128",
	}
	conditions := make([]string, 0, len(domains)+1)
	for _, domain := range domains {
		conditions = append(conditions, "(DOMAIN-SUFFIX,"+domain+")")
	}
	ips := make([]string, 0, len(addresses)+len(addresses6))
	for _, cidr := range addresses {
		ips = append(ips, "(IP-CIDR,"+cidr+",no-resolve)")
	}
	for _, cidr := range addresses6 {
		ips = append(ips, "(IP-CIDR6,"+cidr+",no-resolve)")
	}
	conditions = append(conditions, "(AND,((DST-PORT,443/853),(OR,("+strings.Join(ips, ",")+"))))")
	return conditions
}()

// Analytics, crash reporting and ad hosts the desktop apps people route
// commonly call. Feature flag services (Statsig, LaunchDarkly) are left alone:
// without them the ChatGPT and Claude apps fail to start.
var telemetryConditions = func() []string {
	domains := []string{
		"google-analytics.com", "analytics.google.com", "googletagmanager.com",
		"doubleclick.net", "googlesyndication.com", "googleadservices.com",
		"app-measurement.com", "crashlytics.com", "firebase-settings.crashlytics.com",
		"sentry.io", "sentry-cdn.com", "ingest.sentry.io",
		"segment.io", "segment.com", "api.segment.io", "cdn.segment.com",
		"mixpanel.com", "api-js.mixpanel.com", "amplitude.com", "api2.amplitude.com",
		"hotjar.com", "hotjar.io", "fullstory.com", "heap.io", "heapanalytics.com",
		"intercom-metrics.com", "bugsnag.com", "sessions.bugsnag.com",
		"datadoghq.com", "browser-intake-datadoghq.com", "newrelic.com", "nr-data.net",
		"appcenter.ms", "vortex.data.microsoft.com", "telemetry.discord.com",
		"adservice.google.com", "ads.yahoo.com", "adnxs.com", "criteo.com",
		"mc.yandex.ru", "an.yandex.ru",
	}
	conditions := make([]string, 0, len(domains))
	for _, domain := range domains {
		conditions = append(conditions, "(DOMAIN-SUFFIX,"+domain+")")
	}
	return conditions
}()

var errBadTimeZone = errors.New("not a Windows time zone id")

// --- What a program calls itself ------------------------------------------------

// programInfo is a program's version resource: what Explorer shows as its
// description, product and company. The app builds a readable name from it.
type programInfo struct {
	Description string `json:"description,omitempty"`
	Product     string `json:"product,omitempty"`
	Company     string `json:"company,omitempty"`
}
