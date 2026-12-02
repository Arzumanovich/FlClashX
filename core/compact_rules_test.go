package core

import (
	"os"
	"path/filepath"
	"testing"

	"github.com/metacubex/mihomo/config"
	"github.com/metacubex/mihomo/constant"
)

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
	home := t.TempDir()
	previous := constant.Path.HomeDir()
	constant.SetHomeDir(home)
	t.Cleanup(func() { constant.SetHomeDir(previous) })
	SetCompactRules(true)
	t.Cleanup(func() { SetCompactRules(false) })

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
		"missing": {"type": "http", "behavior": "domain", "url": "https://example.com/b.yaml", "path": "profiles/none"},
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
