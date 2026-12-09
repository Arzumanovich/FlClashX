package core

import (
	"bytes"
	"os"
	"path/filepath"
	"regexp"
	"runtime/debug"
	"slices"
	"strconv"
	"strings"
	"sync"
	"sync/atomic"
	"time"

	"github.com/metacubex/mihomo/common/orderedmap"
	"github.com/metacubex/mihomo/component/geodata"
	_ "github.com/metacubex/mihomo/component/geodata/memconservative"
	"github.com/metacubex/mihomo/component/geodata/router"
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
	geoCategory = regexp.MustCompile(`^[a-z0-9_.!-]+(@[a-z0-9_.!-]+)*$`)
	// A GEOSITE or GEOIP condition inside AND/OR/NOT: (GEOSITE,google).
	nestedGeoRule = regexp.MustCompile(`\((GEOSITE|GEOIP|SRC-GEOIP),([^,()]+)((?:,[^,()]+)*)\)`)
)

func applyCompactRules(raw *config.RawConfig) {
	if !compactRules.Load() {
		return
	}
	applyTunnelResolverPins(raw)
	fetchMissingRuleSets(raw)
	converted := compactRuleProviders(raw)
	geo := map[string]map[string]any{}
	raw.Rule = compactGeoRules(raw.Rule, geo)
	for name, rules := range raw.SubRules {
		raw.SubRules[name] = compactGeoRules(rules, geo)
	}
	raw.DNS.NameServerPolicy = compactNameServerPolicy(raw.DNS.NameServerPolicy, geo)
	if len(geo) > 0 && raw.RuleProvider == nil {
		raw.RuleProvider = map[string]map[string]any{}
	}
	for name, mapping := range geo {
		if _, taken := raw.RuleProvider[name]; !taken {
			raw.RuleProvider[name] = mapping
		}
	}
	recordRuleSetIntervals(raw.RuleProvider)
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
	if err := writeAtomically(target, mrs.Bytes()); err != nil {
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
	if _, ok := geo[name]; ok {
		return name, true
	}
	if strings.Contains(category, "@") {
		if kind != "GEOSITE" {
			return "", false
		}
		// meta-rules-dat has no file per attribute: the set is cut from the
		// GEOSITE.dat the app keeps here, one category decoded, once.
		path, ok := geoSiteAttributeSet(category)
		if !ok {
			return "", false
		}
		geo[name] = map[string]any{
			"type":     "file",
			"behavior": behavior,
			"format":   "mrs",
			"path":     path,
		}
		return name, true
	}
	geo[name] = map[string]any{
		"type":     "http",
		"behavior": behavior,
		"format":   "mrs",
		"url":      geoRuleSetBase + folder + "/" + category + ".mrs",
		"path":     filepath.Join("providers", "geo", folder, category+".mrs"),
		"interval": geoRuleSetInterval,
	}
	return name, true
}

// geosite:a,b keys of the DNS policy, as rule-set:geosite-a,geosite-b over
// the same sets the rules use.
func compactNameServerPolicy(
	policy *orderedmap.OrderedMap[string, any],
	geo map[string]map[string]any,
) *orderedmap.OrderedMap[string, any] {
	if policy == nil || policy.Len() == 0 {
		return policy
	}
	changed := false
	next := orderedmap.New[string, any]()
	for pair := policy.Oldest(); pair != nil; pair = pair.Next() {
		key := pair.Key
		if strings.HasPrefix(strings.ToLower(key), "geosite:") {
			var names []string
			for _, category := range strings.Split(key[len("geosite:"):], ",") {
				name, ok := geoRuleSet("GEOSITE", strings.TrimSpace(category), geo)
				if !ok {
					names = nil
					break
				}
				names = append(names, name)
			}
			if len(names) > 0 {
				key = "rule-set:" + strings.Join(names, ",")
				changed = true
			}
		}
		next.Set(key, pair.Value)
	}
	if !changed {
		return policy
	}
	return next
}

// A category@attribute set built from the local GEOSITE.dat: domains and
// full names only, as mrs has no keyword or regex (nor do the meta-rules-dat
// sets the other categories come from).
func geoSiteAttributeSet(category string) (string, bool) {
	source := constant.Path.GeoSite()
	sourceInfo, err := os.Stat(source)
	if err != nil {
		return "", false
	}
	path := filepath.Join(constant.Path.HomeDir(), "providers", "geo", "geosite", category+".mrs")
	if info, err := os.Stat(path); err == nil && info.Size() > 0 && !info.ModTime().Before(sourceInfo.ModTime()) {
		return path, true
	}
	parts := strings.Split(category, "@")
	loader, err := geodata.GetGeoDataLoader("memconservative")
	if err != nil {
		return "", false
	}
	domains, err := loader.LoadSiteByPath(filepath.Base(source), parts[0])
	if err != nil {
		log.Warnln("[COMPACT] geosite %s stays as it is: %v", category, err)
		return "", false
	}
	var text strings.Builder
	kept, skipped := 0, 0
	for _, domain := range domains {
		if !hasAttributes(domain, parts[1:]) {
			continue
		}
		switch domain.GetType() {
		case router.Domain_Domain:
			text.WriteString("+." + domain.GetValue() + "\n")
		case router.Domain_Full:
			text.WriteString(domain.GetValue() + "\n")
		default:
			skipped++
			continue
		}
		kept++
	}
	if kept == 0 {
		log.Warnln("[COMPACT] geosite %s has no domain mrs can hold", category)
		return "", false
	}
	var mrs bytes.Buffer
	if err := rp.ConvertToMrs([]byte(text.String()), cp.Domain, cp.TextRule, &mrs); err != nil {
		log.Warnln("[COMPACT] geosite %s stays as it is: %v", category, err)
		return "", false
	}
	if err := writeAtomically(path, mrs.Bytes()); err != nil {
		return "", false
	}
	if skipped > 0 {
		log.Infoln("[COMPACT] geosite %s: %d keyword/regex entries left out", category, skipped)
	}
	debug.FreeOSMemory()
	return path, true
}

func hasAttributes(domain *router.Domain, attributes []string) bool {
	for _, wanted := range attributes {
		if !slices.ContainsFunc(domain.GetAttribute(), func(attribute *router.Domain_Attribute) bool {
			return strings.EqualFold(attribute.GetKey(), wanted)
		}) {
			return false
		}
	}
	return true
}

func writeAtomically(path string, data []byte) error {
	if err := os.MkdirAll(filepath.Dir(path), 0o755); err != nil {
		return err
	}
	staged := path + ".new"
	if err := os.WriteFile(staged, data, 0o644); err != nil {
		return err
	}
	if err := os.Rename(staged, path); err != nil {
		_ = os.Remove(staged)
		return err
	}
	return nil
}

// The first connection, before the app has downloaded a set: the tunnel
// fetches it here, directly, so it too runs as mrs from the start. A few at
// a time, under one deadline, so a blocked host cannot hold the start.
var (
	fetchRuleSetTimeout  = 20 * time.Second
	fetchRuleSetDeadline = 30 * time.Second
)

func fetchMissingRuleSets(raw *config.RawConfig) {
	type job struct{ name, url, path string }
	var jobs []job
	for name, mapping := range raw.RuleProvider {
		behavior, _ := mapping["behavior"].(string)
		format, _ := mapping["format"].(string)
		url, _ := mapping["url"].(string)
		declared, _ := mapping["path"].(string)
		if mapping["type"] != "http" || url == "" || declared == "" || format == "mrs" ||
			(behavior != "domain" && behavior != "ipcidr") || mapping["age-secret-key"] != nil {
			continue
		}
		path := constant.Path.Resolve(declared)
		if !constant.Path.IsSafePath(path) {
			continue
		}
		if info, err := os.Stat(path); err == nil && info.Size() > 0 {
			continue
		}
		jobs = append(jobs, job{name, url, path})
	}
	if len(jobs) == 0 {
		return
	}
	started := time.Now()
	limit := make(chan struct{}, 4)
	var wait sync.WaitGroup
	for _, item := range jobs {
		wait.Add(1)
		go func() {
			defer wait.Done()
			limit <- struct{}{}
			defer func() { <-limit }()
			timeout := min(fetchRuleSetTimeout, fetchRuleSetDeadline-time.Since(started))
			if timeout <= 0 {
				return
			}
			data, err := downloadBytes(item.url, timeout, skipCertVerify.Load())
			if err != nil || len(data) == 0 {
				log.Warnln("[COMPACT] rule set %s not fetched: %v", item.name, err)
				return
			}
			if err := writeAtomically(item.path, data); err != nil {
				log.Warnln("[COMPACT] rule set %s not saved: %v", item.name, err)
			}
		}()
	}
	wait.Wait()
	log.Infoln("[COMPACT] fetched %d missing rule sets in %s", len(jobs), time.Since(started).Round(time.Millisecond))
}

// The tunnel's own servers, pinned so that dialing them needs no DNS query:
// after sleep the first lookup of the server's name was the one that failed,
// and each lookup is an open query for that name.
var tunnelHostPins = map[string]string{
	"infomir.online": "178.160.229.108",
}

// In the extension, "system" has no resolver to ask (no /etc/resolv.conf)
// and fails at once, so proxy-server-nameserver keeps only real servers.
func applyTunnelResolverPins(raw *config.RawConfig) {
	if raw.Hosts == nil {
		raw.Hosts = map[string]any{}
	}
	for host, address := range tunnelHostPins {
		if _, set := raw.Hosts[host]; !set {
			raw.Hosts[host] = address
		}
	}
	servers := raw.DNS.ProxyServerNameserver
	kept := servers[:0:0]
	for _, server := range servers {
		if isSystemNameserver(server) {
			continue
		}
		kept = append(kept, server)
	}
	// With nothing else listed mihomo would fall back to its default
	// nameservers; "system" stays rather than change who is asked.
	if len(kept) > 0 && len(kept) != len(servers) {
		log.Infoln("[COMPACT] proxy-server-nameserver without system: %v", kept)
		raw.DNS.ProxyServerNameserver = kept
	}
}

func isSystemNameserver(server string) bool {
	server = strings.TrimSpace(strings.ToLower(server))
	return server == "system" || strings.HasPrefix(server, "system://") || strings.HasPrefix(server, "system#")
}

// The update interval each rule set declares, as the tunnel's config has it:
// an update the app asks for sooner is skipped, since mihomo refreshes each
// set on its own interval and every load is a memory peak in the extension.
var ruleSetIntervals struct {
	sync.Mutex
	byName map[string]time.Duration
}

func recordRuleSetIntervals(providers map[string]map[string]any) {
	intervals := make(map[string]time.Duration, len(providers))
	for name, mapping := range providers {
		if seconds := intervalSeconds(mapping["interval"]); seconds > 0 {
			intervals[name] = time.Duration(seconds) * time.Second
		}
	}
	ruleSetIntervals.Lock()
	ruleSetIntervals.byName = intervals
	ruleSetIntervals.Unlock()
}

func ruleSetInterval(name string) time.Duration {
	ruleSetIntervals.Lock()
	defer ruleSetIntervals.Unlock()
	return ruleSetIntervals.byName[name]
}

func intervalSeconds(value any) int64 {
	switch typed := value.(type) {
	case int:
		return int64(typed)
	case int64:
		return typed
	case uint64:
		return int64(typed)
	case float64:
		return int64(typed)
	case string:
		seconds, _ := strconv.ParseInt(strings.TrimSpace(typed), 10, 64)
		return seconds
	}
	return 0
}

// Above the tunnel's memory watermark rule set updates wait for it to drop.
var ruleUpdatesPaused atomic.Bool

// SetRuleUpdatesPaused is the iOS tunnel's memory guard.
func SetRuleUpdatesPaused(paused bool) {
	if ruleUpdatesPaused.Swap(paused) != paused {
		log.Infoln("[COMPACT] rule set updates %s", map[bool]string{true: "paused", false: "resumed"}[paused])
	}
}

// skipRuleSetUpdate says why the tunnel leaves an update to a rule set out,
// or "" when it runs.
func skipRuleSetUpdate(p cp.Provider) string {
	if !compactRules.Load() {
		return ""
	}
	ruleSet, isRuleSet := p.(*rp.RuleSetProvider)
	if !isRuleSet {
		return ""
	}
	if ruleUpdatesPaused.Load() {
		return "memory high"
	}
	interval := ruleSetInterval(ruleSet.Name())
	if interval <= 0 {
		// A set with no interval of its own (a file the app keeps fresh,
		// a converted mrs) is read again only when it changed.
		if ruleSet.VehicleType() == cp.File && !ruleSet.UpdatedAt().IsZero() {
			if info, err := os.Stat(ruleSet.Vehicle().Path()); err == nil && !info.ModTime().After(ruleSet.UpdatedAt()) {
				return "file unchanged"
			}
		}
		return ""
	}
	if age := time.Since(ruleSet.UpdatedAt()); age < interval {
		return "updated " + age.Round(time.Second).String() + " ago, interval " + interval.String()
	}
	return ""
}

// FreeMemory hands the heap's free pages back to the system: after a rule
// set update, on sleep and from the tunnel's memory guard.
var freeMemoryPending atomic.Bool

func FreeMemory() {
	if !freeMemoryPending.CompareAndSwap(false, true) {
		return
	}
	go func() {
		defer freeMemoryPending.Store(false)
		debug.FreeOSMemory()
	}()
}
