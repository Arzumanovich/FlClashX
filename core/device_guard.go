package core

import (
	"encoding/json"
	"net"
	"net/url"
	"os"
	"path/filepath"
	"strings"

	"github.com/metacubex/mihomo/common/orderedmap"
	"github.com/metacubex/mihomo/config"
	"github.com/metacubex/mihomo/constant"
	"github.com/metacubex/mihomo/log"
)

// The device guard: rules the iOS packet tunnel puts in front of a profile's
// own, for the switches on the app's iOS settings page. The extension writes
// guard.json into the core's home before each start; no file, no change, which
// is every other platform.
//
//   - leak-protection: DNS over TLS/QUIC (port 853) and the well-known DNS over
//     HTTPS resolvers are refused, so an app cannot resolve past the core.
//   - block-trackers: analytics, crash reporting and ad networks are refused.
//
// A resolver the profile's own dns section uses is never refused: with
// respect-rules on, the core's queries go through these rules as well.
const deviceGuardFile = "guard.json"

type deviceGuard struct {
	LeakProtection bool `json:"leak-protection"`
	BlockTrackers  bool `json:"block-trackers"`
}

// Resolvers apps use to bypass the system's DNS.
var dohDomains = []string{
	"dns.google",
	"dns.google.com",
	"cloudflare-dns.com",
	"one.one.one.one",
	"dns.quad9.net",
	"doh.opendns.com",
	"dns.adguard-dns.com",
	"dns.adguard.com",
	"doh.dns.sb",
	"dns.nextdns.io",
	"doh.cleanbrowsing.org",
	"dns.alidns.com",
	"doh.pub",
	"doh.mullvad.net",
	"dns.mullvad.net",
	"dns.controld.com",
	"freedns.controld.com",
	"dns.yandex.net",
	"common.dot.dns.yandex.net",
}

// The same resolvers by address, refused only on 443 (DoH over TCP or HTTP/3):
// plain DNS to them on 53 is hijacked into the core anyway.
var dohAddresses = []string{
	"8.8.8.8/32",
	"8.8.4.4/32",
	"1.1.1.1/32",
	"1.0.0.1/32",
	"9.9.9.9/32",
	"149.112.112.112/32",
	"94.140.14.14/32",
	"94.140.15.15/32",
	"208.67.222.222/32",
	"208.67.220.220/32",
	"77.88.8.8/32",
	"77.88.8.1/32",
	"2001:4860:4860::8888/128",
	"2001:4860:4860::8844/128",
	"2606:4700:4700::1111/128",
	"2606:4700:4700::1001/128",
	"2620:fe::fe/128",
}

var trackerDomains = []string{
	// Google ads and analytics
	"doubleclick.net",
	"googleadservices.com",
	"googlesyndication.com",
	"google-analytics.com",
	"googletagmanager.com",
	"app-measurement.com",
	"firebase-settings.crashlytics.com",
	"crashlytics.com",
	// Crash reporting and product analytics
	"sentry.io",
	"bugsnag.com",
	"sessions.bugsnag.com",
	"amplitude.com",
	"mixpanel.com",
	"api.segment.io",
	"hotjar.com",
	"flurry.com",
	"newrelic.com",
	"nr-data.net",
	// Attribution
	"appsflyer.com",
	"appsflyersdk.com",
	"adjust.com",
	"adjust.world",
	"kochava.com",
	"singular.net",
	"api-adservices.apple.com",
	"iadsdk.apple.com",
	// Ad networks
	"adnxs.com",
	"criteo.com",
	"criteo.net",
	"taboola.com",
	"outbrain.com",
	"scorecardresearch.com",
	"applovin.com",
	"applvn.com",
	"unityads.unity3d.com",
	"ironsrc.com",
	"ironsrc.mobi",
	"inmobi.com",
	"chartboost.com",
	"vungle.com",
	"adcolony.com",
	"mopub.com",
	"pubmatic.com",
	"rubiconproject.com",
	"moatads.com",
	// Yandex and Mail.ru ads and metrics
	"mc.yandex.ru",
	"an.yandex.ru",
	"appmetrica.yandex.net",
	"report.appmetrica.yandex.net",
	"adfox.ru",
	"yandexadexchange.net",
	"top-fwz1.mail.ru",
	"ad.mail.ru",
	"tracker-api.vk-analytics.ru",
}

func loadDeviceGuard() *deviceGuard {
	path := filepath.Join(constant.Path.HomeDir(), deviceGuardFile)
	data, err := os.ReadFile(path)
	if err != nil {
		return nil
	}
	guard := &deviceGuard{}
	if err := json.Unmarshal(data, guard); err != nil {
		log.Warnln("[APP] device guard %s: %v", path, err)
		return nil
	}
	return guard
}

func applyDeviceGuard(raw *config.RawConfig) {
	if guard := loadDeviceGuard(); guard != nil {
		raw.Rule = append(guard.rules(resolverHosts(raw)), raw.Rule...)
	}
}

func (guard *deviceGuard) rules(keep map[string]bool) []string {
	var rules []string
	if guard.LeakProtection {
		rules = append(rules, "DST-PORT,853,REJECT")
		for _, domain := range dohDomains {
			if !keep[domain] {
				rules = append(rules, "DOMAIN-SUFFIX,"+domain+",REJECT")
			}
		}
		for _, cidr := range dohAddresses {
			address := strings.Split(cidr, "/")[0]
			if keep[address] {
				continue
			}
			kind := "IP-CIDR"
			if strings.Contains(address, ":") {
				kind = "IP-CIDR6"
			}
			rules = append(rules, "AND,(("+kind+","+cidr+",no-resolve),(DST-PORT,443)),REJECT")
		}
	}
	if guard.BlockTrackers {
		for _, domain := range trackerDomains {
			if !keep[domain] {
				rules = append(rules, "DOMAIN-SUFFIX,"+domain+",REJECT")
			}
		}
	}
	return rules
}

// The hosts the profile's dns section resolves with, and every parent domain
// of them, so a suffix rule above one is skipped too.
func resolverHosts(raw *config.RawConfig) map[string]bool {
	servers := make([]string, 0, 16)
	servers = append(servers, raw.DNS.NameServer...)
	servers = append(servers, raw.DNS.Fallback...)
	servers = append(servers, raw.DNS.DefaultNameserver...)
	servers = append(servers, raw.DNS.ProxyServerNameserver...)
	servers = append(servers, raw.DNS.DirectNameServer...)
	for _, policy := range []*orderedmap.OrderedMap[string, any]{
		raw.DNS.NameServerPolicy, raw.DNS.ProxyServerNameserverPolicy,
	} {
		if policy == nil {
			continue
		}
		for pair := policy.Oldest(); pair != nil; pair = pair.Next() {
			switch value := pair.Value.(type) {
			case string:
				servers = append(servers, strings.Split(value, ";")...)
			case []any:
				for _, item := range value {
					if text, ok := item.(string); ok {
						servers = append(servers, text)
					}
				}
			case []string:
				servers = append(servers, value...)
			}
		}
	}
	hosts := map[string]bool{}
	for _, server := range servers {
		host := resolverHost(server)
		if host == "" {
			continue
		}
		hosts[host] = true
		labels := strings.Split(host, ".")
		for i := 1; i < len(labels)-1; i++ {
			hosts[strings.Join(labels[i:], ".")] = true
		}
	}
	return hosts
}

func resolverHost(server string) string {
	server = strings.TrimSpace(server)
	if server == "" {
		return ""
	}
	if !strings.Contains(server, "://") {
		server = "udp://" + server
	}
	parsed, err := url.Parse(server)
	if err != nil {
		return ""
	}
	host := parsed.Hostname()
	if ip := net.ParseIP(host); ip != nil {
		return ip.String()
	}
	return strings.ToLower(host)
}
