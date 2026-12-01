package core

import (
	"testing"

	"github.com/metacubex/mihomo/component/process"
	"github.com/metacubex/mihomo/config"
	"github.com/metacubex/mihomo/rules"
	RC "github.com/metacubex/mihomo/rules/common"
)

func TestAppRoutingRuleParsesAsALogicRule(t *testing.T) {
	cases := map[string][]string{
		"one app":  {`C:\Apps\Telegram\Telegram.exe`},
		"two apps": {`C:\Apps\Telegram\Telegram.exe`, "Discord.exe"},
	}
	for name, apps := range cases {
		t.Run(name, func(t *testing.T) {
			var routes []appRoute
			for _, app := range apps {
				route, ok := newAppRoute(app)
				if !ok {
					t.Fatalf("newAppRoute(%q) refused", app)
				}
				routes = append(routes, route)
			}
			line := appRoutingRule(routes)
			if _, err := parseRuleLine(line); err != nil {
				t.Fatalf("mihomo rejected %q: %v", line, err)
			}
		})
	}
}

func parseRuleLine(line string) (any, error) {
	tp, payload, target, params := RC.ParseRulePayload(line, true)
	return rules.ParseRule(tp, payload, target, params, nil)
}

func TestAppRoutingGatesTheProfile(t *testing.T) {
	t.Cleanup(func() { handleSetAppRouting(AppRoutingParams{}) })
	handleSetAppRouting(AppRoutingParams{Enable: true, Apps: []string{"Telegram.exe", "bad,name.exe"}})

	raw := config.DefaultRawConfig()
	raw.FindProcessMode = process.FindProcessOff
	raw.Rule = []string{"MATCH,PROXY"}
	applyAppRouting(raw)

	if raw.FindProcessMode != process.FindProcessAlways {
		t.Errorf("find-process-mode = %v, want always", raw.FindProcessMode)
	}
	want := "NOT,((PROCESS-NAME,Telegram.exe)),DIRECT"
	if len(raw.Rule) != 2 || raw.Rule[0] != want || raw.Rule[1] != "MATCH,PROXY" {
		t.Errorf("rules = %q, want the gate %q ahead of the profile's", raw.Rule, want)
	}
	if mode := appRoutingFindProcessMode(process.FindProcessOff); mode != process.FindProcessAlways {
		t.Errorf("an update turned process lookup %v under the gate", mode)
	}
}

func TestAppRoutingOffLeavesTheProfile(t *testing.T) {
	handleSetAppRouting(AppRoutingParams{Enable: false, Apps: []string{"Telegram.exe"}})
	raw := config.DefaultRawConfig()
	raw.Rule = []string{"MATCH,PROXY"}
	applyAppRouting(raw)
	if len(raw.Rule) != 1 {
		t.Errorf("rules = %q, want the profile's alone", raw.Rule)
	}
}

func TestAppRoutingExceptionsParse(t *testing.T) {
	cases := map[string]string{
		".ru":            "(DOMAIN-SUFFIX,ru)",
		"VK.com":         "(DOMAIN-SUFFIX,vk.com)",
		"*.yandex.ru":    "(DOMAIN-SUFFIX,yandex.ru)",
		".рф":            "(DOMAIN-SUFFIX,xn--p1ai)",
		"keyword:sber":   "(DOMAIN-KEYWORD,sber)",
		"geoip:ru":       "(GEOIP,RU)",
		"geosite:google": "(GEOSITE,google)",
		"10.0.0.1/8":     "(IP-CIDR,10.0.0.0/8)",
		"1.1.1.1":        "(IP-CIDR,1.1.1.1/32)",
		"2001:db8::/32":  "(IP-CIDR6,2001:db8::/32)",
	}
	for input, want := range cases {
		got, ok := parseException(input)
		if !ok || got != want {
			t.Errorf("parseException(%q) = %q, %v; want %q", input, got, ok, want)
		}
	}
	for _, bad := range []string{"", "a,b", "a b", "(x)"} {
		if _, ok := parseException(bad); ok {
			t.Errorf("parseException(%q) accepted", bad)
		}
	}
}

func TestAppRoutingExceptionRulesParse(t *testing.T) {
	// GEOIP and GEOSITE load geodata when parsed, so the strings alone are
	// checked for them, in TestAppRoutingExceptionsParse.
	t.Cleanup(func() { handleSetAppRouting(AppRoutingParams{}) })
	for name, params := range map[string]AppRoutingParams{
		"one shared": {Exceptions: []string{".ru"}},
		"shared":     {Exceptions: []string{".ru", ".рф", "keyword:sber", "10.0.0.0/8"}},
		"per app": {AppExceptions: map[string][]string{
			`C:\Apps\Chrome\chrome.exe`: {".ru"},
			"Telegram.exe":              {"vk.com", "keyword:sber", "2001:db8::/32"},
		}},
	} {
		t.Run(name, func(t *testing.T) {
			params.Enable = true
			params.Apps = []string{`C:\Apps\Chrome\chrome.exe`, "Telegram.exe"}
			handleSetAppRouting(params)
			apps, _ := appRoutes()
			rules := appRoutingRules(apps)
			if len(rules) < 2 {
				t.Fatalf("rules = %q, want the gate and the exceptions", rules)
			}
			for _, line := range rules {
				if _, err := parseRuleLine(line); err != nil {
					t.Errorf("mihomo rejected %q: %v", line, err)
				}
			}
		})
	}
}

func TestAppRoutingMatchesAreRecordedPerApp(t *testing.T) {
	resetAppRoutingMatches()
	t.Cleanup(resetAppRoutingMatches)
	recordAppRoutingMatch("chrome.exe", `C:\Apps\Chrome\chrome.exe`, appMatchSelf)
	recordAppRoutingMatch("chrome.exe", `C:\Apps\Chrome\chrome.exe`, appMatchSelf)
	recordAppRoutingMatch("chrome.exe", `C:\Apps\Chrome\updater.exe`, appMatchFolder)
	matches := handleGetAppRoutingMatches()
	if len(matches) != 2 || matches[0].Connections != 2 || matches[1].Reason != appMatchFolder {
		t.Errorf("matches = %+v", matches)
	}
}

func TestAppRoutingPatternsJoinTheGate(t *testing.T) {
	t.Cleanup(func() { handleSetAppRouting(AppRoutingParams{}) })
	handleSetAppRouting(AppRoutingParams{
		Enable:     true,
		Folders:    []string{`C:\Games\`},
		Publishers: []string{"Valve"},
	})
	apps, enabled := appRoutes()
	if !enabled || len(apps) != 2 {
		t.Fatalf("apps = %+v, enabled = %v; want the two patterns", apps, enabled)
	}
	if apps[1].publisher != "valve" {
		t.Errorf("publisher = %q, want it lower case", apps[1].publisher)
	}
	for _, line := range appRoutingRules(apps) {
		if _, err := parseRuleLine(line); err != nil {
			t.Errorf("mihomo rejected %q: %v", line, err)
		}
	}
}
