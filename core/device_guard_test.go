package core

import (
	"os"
	"path/filepath"
	"slices"
	"testing"

	"github.com/metacubex/mihomo/config"
	"github.com/metacubex/mihomo/constant"
)

func TestDeviceGuardRulesParse(t *testing.T) {
	guard := &deviceGuard{LeakProtection: true, BlockTrackers: true}
	raw := config.DefaultRawConfig()
	raw.Rule = append(guard.rules(nil), "MATCH,DIRECT")
	if _, err := config.ParseRawConfig(raw); err != nil {
		t.Fatalf("guard rules do not parse: %v", err)
	}
}

func TestDeviceGuardKeepsProfileResolvers(t *testing.T) {
	raw := config.DefaultRawConfig()
	raw.DNS.NameServer = []string{"https://dns.google/dns-query", "tls://1.1.1.1"}
	guard := &deviceGuard{LeakProtection: true}
	rules := guard.rules(resolverHosts(raw))
	if slices.Contains(rules, "DOMAIN-SUFFIX,dns.google,REJECT") {
		t.Fatal("refused the profile's own resolver")
	}
	if slices.Contains(rules, "AND,((IP-CIDR,1.1.1.1/32,no-resolve),(DST-PORT,443)),REJECT") {
		t.Fatal("refused the profile's own resolver address")
	}
	if !slices.Contains(rules, "DOMAIN-SUFFIX,cloudflare-dns.com,REJECT") {
		t.Fatal("missing a resolver the profile does not use")
	}
}

func TestDeviceGuardFromHome(t *testing.T) {
	home := t.TempDir()
	previous := constant.Path.HomeDir()
	constant.SetHomeDir(home)
	defer constant.SetHomeDir(previous)

	raw := config.DefaultRawConfig()
	raw.Rule = []string{"MATCH,DIRECT"}
	applyDeviceGuard(raw)
	if len(raw.Rule) != 1 {
		t.Fatalf("rules changed without guard.json: %v", raw.Rule)
	}
	if err := os.WriteFile(filepath.Join(home, deviceGuardFile), []byte(`{"block-trackers":true}`), 0o644); err != nil {
		t.Fatal(err)
	}
	applyDeviceGuard(raw)
	if raw.Rule[len(raw.Rule)-1] != "MATCH,DIRECT" || len(raw.Rule) != len(trackerDomains)+1 {
		t.Fatalf("tracker rules not put first: %d rules", len(raw.Rule))
	}
}
