package core

import (
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"testing"
	"time"

	"github.com/metacubex/mihomo/common/orderedmap"
	"github.com/metacubex/mihomo/component/geodata/router"
	"github.com/metacubex/mihomo/config"
	"github.com/metacubex/mihomo/constant"
	"google.golang.org/protobuf/proto"
)

func compactHome(t *testing.T) string {
	t.Helper()
	home := t.TempDir()
	previous := constant.Path.HomeDir()
	constant.SetHomeDir(home)
	t.Cleanup(func() { constant.SetHomeDir(previous) })
	SetCompactRules(true)
	t.Cleanup(func() { SetCompactRules(false) })
	return home
}

func TestCompactGeoRulesBecomeRuleSets(t *testing.T) {
	geo := map[string]map[string]any{}
	rules := compactGeoRules([]string{
		"GEOSITE,YouTube,Proxy",
		"GEOIP,CN,DIRECT,no-resolve",
		"GEOIP,LAN,DIRECT",
		"SRC-GEOIP,cn,DIRECT",
		"AND,((GEOSITE,google),(NETWORK,udp)),REJECT",
		"GEOSITE,google@cn,DIRECT",
		"DOMAIN,example.com,DIRECT",
	}, geo)
	want := []string{
		"RULE-SET,geosite-youtube,Proxy",
		"RULE-SET,geoip-cn,DIRECT,no-resolve",
		"RULE-SET,geoip-private,DIRECT",
		"RULE-SET,geoip-cn,DIRECT,src",
		"AND,((RULE-SET,geosite-google),(NETWORK,udp)),REJECT",
		"GEOSITE,google@cn,DIRECT",
		"DOMAIN,example.com,DIRECT",
	}
	for index := range want {
		if rules[index] != want[index] {
			t.Errorf("rule %d = %q, want %q", index, rules[index], want[index])
		}
	}
	if geo["geosite-youtube"]["url"] != geoRuleSetBase+"geosite/youtube.mrs" ||
		geo["geoip-private"]["behavior"] != "ipcidr" || len(geo) != 4 {
		t.Errorf("geo sets = %v", geo)
	}
}

func TestCompactRulesConvertDownloadedSets(t *testing.T) {
	home := compactHome(t)
	server := httptest.NewServer(http.NotFoundHandler())
	t.Cleanup(server.Close)

	source := filepath.Join("profiles", "providers", "1", "rules", "abc")
	if err := os.MkdirAll(filepath.Join(home, filepath.Dir(source)), 0o755); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(home, source), []byte("payload:\n  - '+.example.com'\n  - 'example.org'\n"), 0o644); err != nil {
		t.Fatal(err)
	}
	raw := config.DefaultRawConfig()
	raw.RuleProvider = map[string]map[string]any{
		"sites":   {"type": "http", "behavior": "domain", "url": "https://example.com/a.yaml", "path": source, "interval": 3600},
		"missing": {"type": "http", "behavior": "domain", "url": server.URL + "/b.yaml", "path": "profiles/none"},
		"rules":   {"type": "http", "behavior": "classical", "url": "https://example.com/c.yaml", "path": source},
	}
	raw.Rule = []string{"RULE-SET,sites,DIRECT", "MATCH,DIRECT"}
	applyCompactRules(raw)

	sites := raw.RuleProvider["sites"]
	if sites["type"] != "file" || sites["format"] != "mrs" || sites["url"] != nil {
		t.Fatalf("sites = %v", sites)
	}
	if info, err := os.Stat(sites["path"].(string)); err != nil || info.Size() == 0 {
		t.Fatalf("no mrs at %v: %v", sites["path"], err)
	}
	if raw.RuleProvider["missing"]["type"] != "http" || raw.RuleProvider["rules"]["type"] != "http" {
		t.Errorf("untouched sets changed: %v", raw.RuleProvider)
	}
	if _, err := config.ParseRawConfig(raw); err != nil {
		t.Fatalf("parse: %v", err)
	}
}

func TestCompactRulesFetchASetNotDownloadedYet(t *testing.T) {
	home := compactHome(t)
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
		_, _ = w.Write([]byte("payload:\n  - '+.example.com'\n"))
	}))
	t.Cleanup(server.Close)
	raw := config.DefaultRawConfig()
	raw.RuleProvider = map[string]map[string]any{
		"sites": {"type": "http", "behavior": "domain", "url": server.URL + "/a.yaml", "path": "profiles/providers/2/rules/x"},
	}
	applyCompactRules(raw)
	if _, err := os.Stat(filepath.Join(home, "profiles/providers/2/rules/x")); err != nil {
		t.Fatalf("source not fetched: %v", err)
	}
	if raw.RuleProvider["sites"]["format"] != "mrs" {
		t.Fatalf("sites = %v", raw.RuleProvider["sites"])
	}
}

func TestCompactNameServerPolicyUsesTheRuleSets(t *testing.T) {
	compactHome(t)
	raw := config.DefaultRawConfig()
	policy := orderedmap.New[string, any]()
	policy.Set("geosite:cn,apple", []string{"223.5.5.5"})
	policy.Set("example.com", []string{"1.1.1.1"})
	raw.DNS.NameServerPolicy = policy
	applyCompactRules(raw)
	first := raw.DNS.NameServerPolicy.Oldest()
	if first.Key != "rule-set:geosite-cn,geosite-apple" || first.Next().Key != "example.com" {
		t.Fatalf("policy = %v, %v", first.Key, first.Next().Key)
	}
	if raw.RuleProvider["geosite-apple"]["format"] != "mrs" {
		t.Fatalf("providers = %v", raw.RuleProvider)
	}
}

func TestCompactGeoSiteAttributeIsCutFromTheLocalDatabase(t *testing.T) {
	home := compactHome(t)
	attribute := []*router.Domain_Attribute{{Key: "cn", TypedValue: &router.Domain_Attribute_BoolValue{BoolValue: true}}}
	list := &router.GeoSiteList{Entry: []*router.GeoSite{{
		CountryCode: "GOOGLE",
		Domain: []*router.Domain{
			{Type: router.Domain_Domain, Value: "google.cn", Attribute: attribute},
			{Type: router.Domain_Full, Value: "www.g.cn", Attribute: attribute},
			{Type: router.Domain_Plain, Value: "googlecn", Attribute: attribute},
			{Type: router.Domain_Domain, Value: "google.com"},
		},
	}}}
	data, err := proto.Marshal(list)
	if err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(home, "GeoSite.dat"), data, 0o644); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(constant.Path.GeoSite(), data, 0o644); err != nil {
		t.Fatal(err)
	}
	raw := config.DefaultRawConfig()
	raw.Rule = []string{"GEOSITE,google@cn,DIRECT", "MATCH,DIRECT"}
	applyCompactRules(raw)
	if raw.Rule[0] != "RULE-SET,geosite-google@cn,DIRECT" {
		t.Fatalf("rule = %q", raw.Rule[0])
	}
	set := raw.RuleProvider["geosite-google@cn"]
	if set["type"] != "file" {
		t.Fatalf("set = %v", set)
	}
	if _, err := config.ParseRawConfig(raw); err != nil {
		t.Fatalf("parse: %v", err)
	}
}

func TestTunnelResolverPinsDropSystemAndPinTheServer(t *testing.T) {
	raw := &config.RawConfig{}
	raw.DNS.ProxyServerNameserver = []string{"77.88.8.8", "system"}
	applyTunnelResolverPins(raw)
	if got := raw.DNS.ProxyServerNameserver; len(got) != 1 || got[0] != "77.88.8.8" {
		t.Fatalf("proxy-server-nameserver = %v", got)
	}
	if got := raw.Hosts["infomir.online"]; got != "178.160.229.108" {
		t.Fatalf("hosts infomir.online = %v", got)
	}

	own := &config.RawConfig{Hosts: map[string]any{"infomir.online": "10.0.0.1"}}
	own.DNS.ProxyServerNameserver = []string{"system"}
	applyTunnelResolverPins(own)
	if got := own.Hosts["infomir.online"]; got != "10.0.0.1" {
		t.Fatalf("the profile's own host was replaced: %v", got)
	}
	if got := own.DNS.ProxyServerNameserver; len(got) != 1 || got[0] != "system" {
		t.Fatalf("a lone system was dropped: %v", got)
	}
}

func TestRuleSetIntervalsAreRecorded(t *testing.T) {
	recordRuleSetIntervals(map[string]map[string]any{
		"a": {"interval": 86400},
		"b": {"interval": "3600"},
		"c": {},
	})
	if got := ruleSetInterval("a"); got != 24*time.Hour {
		t.Fatalf("a = %v", got)
	}
	if got := ruleSetInterval("b"); got != time.Hour {
		t.Fatalf("b = %v", got)
	}
	if got := ruleSetInterval("c"); got != 0 {
		t.Fatalf("c = %v", got)
	}
}
