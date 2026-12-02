package core

import (
	"bytes"
	"os"
	"path/filepath"
	"regexp"
	"runtime/debug"
	"strings"
	"sync/atomic"

	"github.com/metacubex/mihomo/config"
	"github.com/metacubex/mihomo/constant"
	cp "github.com/metacubex/mihomo/constant/provider"
	"github.com/metacubex/mihomo/log"
	rp "github.com/metacubex/mihomo/rules/provider"
)

// The iOS packet tunnel lives under a 50 MB limit. A domain or IP-CIDR rule
// set kept as yaml or text becomes a trie many times the file's size, and a
// GEOSITE or GEOIP rule loads its whole database. In compact mode the core
// runs every such set as mrs, the succinct form mihomo reads in place, and
// each geo category as its own small mrs set from meta-rules-dat, the way
// iOS clients that live under the same limit do.
var compactRules atomic.Bool

// SetCompactRules turns compact mode on for this process: the iOS tunnel's.
func SetCompactRules(on bool) {
	compactRules.Store(on)
}

const (
	geoRuleSetBase     = "https://raw.githubusercontent.com/MetaCubeX/meta-rules-dat/meta/geo/"
	geoRuleSetInterval = 3 * 24 * 3600
)

var (
	// meta-rules-dat has a file per category, none per @attribute.
	geoCategory = regexp.MustCompile(`^[a-z0-9_.!-]+$`)
	// A GEOSITE or GEOIP condition inside AND/OR/NOT: (GEOSITE,google).
	nestedGeoRule = regexp.MustCompile(`\((GEOSITE|GEOIP|SRC-GEOIP),([^,()]+)((?:,[^,()]+)*)\)`)
)

func applyCompactRules(raw *config.RawConfig) {
	if !compactRules.Load() {
		return
	}
	converted := compactRuleProviders(raw)
	geo := map[string]map[string]any{}
	raw.Rule = compactGeoRules(raw.Rule, geo)
	for name, rules := range raw.SubRules {
		raw.SubRules[name] = compactGeoRules(rules, geo)
	}
	if len(geo) > 0 && raw.RuleProvider == nil {
		raw.RuleProvider = map[string]map[string]any{}
	}
	for name, mapping := range geo {
		if _, taken := raw.RuleProvider[name]; !taken {
			raw.RuleProvider[name] = mapping
		}
	}
	if converted > 0 || len(geo) > 0 {
		log.Infoln("[COMPACT] %d rule sets read as mrs, %d geo categories as mrs sets", converted, len(geo))
	}
	// The conversions decoded whole files; hand that memory back before
	// mihomo starts loading the rest.
	debug.FreeOSMemory()
}

// Points every domain and IP-CIDR set the app already downloaded at an mrs
// copy, converted when the source is newer. The app keeps the source fresh
// and mirrors it here; a set not on disk yet loads as the profile says.
func compactRuleProviders(raw *config.RawConfig) int {
	converted := 0
	for name, mapping := range raw.RuleProvider {
		behavior, _ := mapping["behavior"].(string)
		format, _ := mapping["format"].(string)
		if behavior != "domain" && behavior != "ipcidr" {
			continue
		}
		if format == "mrs" || mapping["type"] == "inline" || mapping["age-secret-key"] != nil {
			continue
		}
		declared, _ := mapping["path"].(string)
		if declared == "" {
			continue
		}
		source := constant.Path.Resolve(declared)
		target := source + ".mrs"
		if !constant.Path.IsSafePath(source) || !freshMrs(source, target, behavior, format) {
			continue
		}
		mapping["type"] = "file"
		mapping["format"] = "mrs"
		mapping["path"] = target
		delete(mapping, "url")
		delete(mapping, "interval")
		delete(mapping, "proxy")
		delete(mapping, "header")
		converted++
		log.Debugln("[COMPACT] rule set %s as mrs", name)
	}
	return converted
}

func freshMrs(source, target, behavior, format string) bool {
	sourceInfo, err := os.Stat(source)
	if err != nil || sourceInfo.Size() == 0 {
		return false
	}
	if targetInfo, err := os.Stat(target); err == nil && targetInfo.Size() > 0 &&
		!targetInfo.ModTime().Before(sourceInfo.ModTime()) {
		return true
	}
	ruleBehavior, err := cp.ParseBehavior(behavior)
	if err != nil {
		return false
	}
	ruleFormat, err := cp.ParseRuleFormat(format)
	if err != nil || ruleFormat == cp.MrsRule {
		return false
	}
	buf, err := os.ReadFile(source)
	if err != nil {
		return false
	}
	var mrs bytes.Buffer
	if err := rp.ConvertToMrs(buf, ruleBehavior, ruleFormat, &mrs); err != nil {
		log.Warnln("[COMPACT] %s stays as it is: %v", filepath.Base(source), err)
		return false
	}
	staged := target + ".new"
	if err := os.WriteFile(staged, mrs.Bytes(), 0o644); err != nil {
		return false
	}
	if err := os.Rename(staged, target); err != nil {
		_ = os.Remove(staged)
		return false
	}
	debug.FreeOSMemory()
	return true
}

// Rewrites GEOSITE,x and GEOIP,x (at the top level and inside logic rules)
// to RULE-SET over a per-category mrs set, collecting those sets in geo.
func compactGeoRules(rules []string, geo map[string]map[string]any) []string {
	for index, rule := range rules {
		rules[index] = compactGeoRule(rule, geo)
	}
	return rules
}

func compactGeoRule(rule string, geo map[string]map[string]any) string {
	parts := strings.Split(rule, ",")
	if len(parts) >= 3 {
		kind := strings.ToUpper(strings.TrimSpace(parts[0]))
		if kind == "GEOSITE" || kind == "GEOIP" || kind == "SRC-GEOIP" {
			if name, ok := geoRuleSet(kind, strings.TrimSpace(parts[1]), geo); ok {
				params := parts[2:]
				if kind == "SRC-GEOIP" {
					params = append(params, "src")
				}
				return strings.Join(append([]string{"RULE-SET", name}, params...), ",")
			}
			return rule
		}
	}
	if !strings.Contains(rule, "(") {
		return rule
	}
	return nestedGeoRule.ReplaceAllStringFunc(rule, func(match string) string {
		groups := nestedGeoRule.FindStringSubmatch(match)
		kind := strings.ToUpper(groups[1])
		name, ok := geoRuleSet(kind, strings.TrimSpace(groups[2]), geo)
		if !ok {
			return match
		}
		params := groups[3]
		if kind == "SRC-GEOIP" {
			params += ",src"
		}
		return "(RULE-SET," + name + params + ")"
	})
}

func geoRuleSet(kind, category string, geo map[string]map[string]any) (string, bool) {
	category = strings.ToLower(category)
	if !geoCategory.MatchString(category) {
		return "", false
	}
	folder, behavior := "geosite", "domain"
	if kind != "GEOSITE" {
		folder, behavior = "geoip", "ipcidr"
		if category == "lan" {
			category = "private"
		}
	}
	name := folder + "-" + category
	if _, ok := geo[name]; !ok {
		geo[name] = map[string]any{
			"type":     "http",
			"behavior": behavior,
			"format":   "mrs",
			"url":      geoRuleSetBase + folder + "/" + category + ".mrs",
			"path":     filepath.Join("providers", "geo", folder, category+".mrs"),
			"interval": geoRuleSetInterval,
		}
	}
	return name, true
}
