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
