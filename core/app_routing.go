package core

import (
	"fmt"
	"net/netip"
	"path/filepath"
	"sort"
	"strings"
	"sync"
	"time"

	"github.com/metacubex/mihomo/component/process"
	"github.com/metacubex/mihomo/config"
	"github.com/metacubex/mihomo/log"
	"golang.org/x/net/idna"
)

// App routing sends only the chosen applications through the profile: every
// other connection goes DIRECT ahead of the profile's own rules. A chosen app
// covers the processes it starts and the helpers installed beside it (see
// app_routing_windows.go), so Discord's updater or a browser's renderer go the
// way the app does.
//
// The host sends the list with setAppRouting before setupConfig; it takes
// effect with the next config the core loads.
type AppRoutingParams struct {
	Enable bool `json:"enable"`
	// Executable paths, or bare executable names.
	Apps []string `json:"apps"`
	// Destinations every chosen app reaches directly (see parseException).
	Exceptions []string `json:"exceptions"`
	// Destinations one chosen app reaches directly, by its path as in Apps.
	AppExceptions map[string][]string `json:"app-exceptions"`
	// Every program under these folders counts as chosen.
	Folders []string `json:"folders"`
	// Every program whose publisher (its file's company) contains one of
	// these counts as chosen; Windows only.
	Publishers []string `json:"publishers"`

	// The Core's own checks (the status panel's IP, service checks) follow
	// the chosen apps' route instead of going DIRECT under the gate.
	ProbeThroughVPN bool `json:"probe-through-vpn"`
	// The chosen apps' UDP never takes an exception's DIRECT, and public DNS
	// over HTTPS endpoints are refused, so the apps fall back to the system
	// resolver, which the Core answers.
	LeakProtection bool `json:"leak-protection"`
	// The chosen apps' IPv6 is refused: a node without IPv6 would otherwise
	// fail those connections slowly, and browsers retry over IPv4 at once.
	BlockIPv6 bool `json:"block-ipv6"`
	// Known telemetry and ad hosts are refused for the chosen apps.
	BlockTelemetry bool `json:"block-telemetry"`
	// Processes the chosen apps started go their way even after the process
	// between them exited, and programs from the same Store publisher's
	// packages count as related (Windows only).
	RelatedProcesses bool `json:"related-processes"`
	// How often the process tracker looks, in seconds; 0 is the default.
	TrackSeconds int `json:"track-seconds"`
}

type appRoute struct {
	// The executable's file name, as PROCESS-NAME rules compare it.
	name string
	// Its full path, lower case; empty when the host gave only a name.
	path string
	// The folder whose executables count as the app's own helpers; empty when
	// that folder is shared (system folders, drive roots).
	folder string
	// For a publisher pattern: the lower-case text its company must contain.
	publisher string
	// The path with its version folders dropped (stableAppPath): the same
	// program after an update.
	stable string
}

// Patterns stand in the gate under a name no executable has, which the
// resolver answers with for the programs they cover.
const appPatternPrefix = "@"

// The name the Core's own checks carry through the gate.
const appProbeName = appPatternPrefix + "probe"

var appRouting struct {
	sync.RWMutex
	enabled bool
	apps    []appRoute
	// Rule conditions, as in a logic rule: (DOMAIN-SUFFIX,ru).
	exceptions []string
	// By the app's rule name.
	appExceptions map[string][]string

	probeThroughVPN  bool
	leakProtection   bool
	blockIPv6        bool
	blockTelemetry   bool
	relatedProcesses bool
}

func handleSetAppRouting(params AppRoutingParams) bool {
	apps := make([]appRoute, 0, len(params.Apps))
	seen := map[string]bool{}
	for _, value := range params.Apps {
		route, ok := newAppRoute(value)
		if !ok || seen[strings.ToLower(route.name)+"|"+route.path] {
			continue
		}
		seen[strings.ToLower(route.name)+"|"+route.path] = true
		apps = append(apps, route)
	}
	for index, folder := range params.Folders {
		folder = strings.TrimSpace(folder)
		if folder == "" {
			continue
		}
		apps = append(apps, appRoute{
			name:   fmt.Sprintf("%sfolder-%d", appPatternPrefix, index),
			folder: strings.TrimRight(strings.ToLower(filepath.Clean(folder)), `\/`),
		})
	}
	for index, publisher := range params.Publishers {
		publisher = strings.ToLower(strings.TrimSpace(publisher))
		if publisher == "" {
			continue
		}
		apps = append(apps, appRoute{
			name:      fmt.Sprintf("%spublisher-%d", appPatternPrefix, index),
			publisher: publisher,
		})
	}
	appExceptions := map[string][]string{}
	for key, values := range params.AppExceptions {
		route, ok := newAppRoute(key)
		if !ok {
			continue
		}
		name := strings.ToLower(route.name)
		appExceptions[name] = append(appExceptions[name], parseExceptions(values)...)
	}
	appRouting.Lock()
	appRouting.enabled = params.Enable && len(apps) > 0
	appRouting.apps = apps
	appRouting.exceptions = parseExceptions(params.Exceptions)
	appRouting.appExceptions = appExceptions
	appRouting.probeThroughVPN = params.ProbeThroughVPN
	appRouting.leakProtection = params.LeakProtection
	appRouting.blockIPv6 = params.BlockIPv6
	appRouting.blockTelemetry = params.BlockTelemetry
	appRouting.relatedProcesses = params.RelatedProcesses
	enabled := appRouting.enabled
	appRouting.Unlock()
	resetAppRoutingMatches()
	installAppRoutingResolver(enabled)
	setProcessTracking(enabled && params.RelatedProcesses, time.Duration(params.TrackSeconds)*time.Second)
	return true
}

func newAppRoute(value string) (appRoute, bool) {
	value = strings.TrimSpace(value)
	if value == "" {
		return appRoute{}, false
	}
	name := value
	var path string
	if strings.ContainsAny(value, `\/`) {
		name = filepath.Base(value)
		path = strings.ToLower(filepath.Clean(value))
	}
	// The name goes into a logic rule, whose payload these would break.
	if name == "" || strings.ContainsAny(name, ",()") {
		log.Warnln("[AppRouting] skipped %q: its name cannot be matched by a rule", value)
		return appRoute{}, false
	}
	return appRoute{name: name, path: path, folder: helperFolder(path), stable: stableAppPath(path)}, true
}

// parseException turns what a person typed into a rule condition:
//
//	.ru, ru, vk.com    the domain and its subdomains (IDN as punycode: .рф)
//	keyword:yandex     any domain containing the word
//	geosite:category   a geosite list
//	geoip:RU           addresses a country holds
//	1.2.3.0/24, ::1    addresses
func parseException(value string) (string, bool) {
	value = strings.ToLower(strings.TrimSpace(value))
	if value == "" || strings.ContainsAny(value, ",() \t") {
		return "", false
	}
	if kind, rest, ok := strings.Cut(value, ":"); ok && !strings.Contains(rest, ":") {
		switch kind {
		case "geoip":
			return "(GEOIP," + strings.ToUpper(rest) + ")", rest != ""
		case "geosite":
			return "(GEOSITE," + rest + ")", rest != ""
		case "keyword":
			return "(DOMAIN-KEYWORD," + rest + ")", rest != ""
		}
	}
	if prefix, err := netip.ParsePrefix(value); err == nil {
		return cidrCondition(prefix.Masked()), true
	}
	if addr, err := netip.ParseAddr(value); err == nil {
		return cidrCondition(netip.PrefixFrom(addr, addr.BitLen())), true
	}
	domain := strings.TrimPrefix(strings.TrimPrefix(value, "*"), ".")
	ascii, err := idna.Lookup.ToASCII(domain)
	if err != nil || ascii == "" {
		// A bare top-level domain such as рф fails the lookup profile's
		// checks; its punycode is still what rules match.
		if ascii, err = idna.Punycode.ToASCII(domain); err != nil || ascii == "" {
			return "", false
		}
	}
	return "(DOMAIN-SUFFIX," + ascii + ")", true
}

func cidrCondition(prefix netip.Prefix) string {
	if prefix.Addr().Is4() {
		return "(IP-CIDR," + prefix.String() + ")"
	}
	return "(IP-CIDR6," + prefix.String() + ")"
}

func parseExceptions(values []string) []string {
	conditions := make([]string, 0, len(values))
	seen := map[string]bool{}
	for _, value := range values {
		condition, ok := parseException(value)
		if !ok {
			log.Warnln("[AppRouting] skipped exception %q", value)
			continue
		}
		if !seen[condition] {
			seen[condition] = true
			conditions = append(conditions, condition)
		}
	}
	return conditions
}

// anyOf joins conditions into one: NOT and AND take each part as one rule,
// and OR needs at least two.
func anyOf(conditions []string) string {
	if len(conditions) == 1 {
		return conditions[0]
	}
	return "(OR,(" + strings.Join(conditions, ",") + "))"
}

func appRoutes() ([]appRoute, bool) {
	appRouting.RLock()
	defer appRouting.RUnlock()
	return appRouting.apps, appRouting.enabled
}

// applyAppRouting puts the gate in front of the profile's rules: anything not
// from a chosen app goes DIRECT, and the chosen apps carry on through the
// profile as before. Matching needs every connection's process, so the find
// process mode is pinned to always.
func applyAppRouting(raw *config.RawConfig) {
	apps, enabled := appRoutes()
	if !enabled {
		return
	}
	raw.FindProcessMode = process.FindProcessAlways
	raw.Rule = append(appRoutingRules(apps), raw.Rule...)
}

// appRoutingRules is the gate, then the exceptions: past the gate only the
// chosen apps' connections remain, so the shared exceptions need no process
// condition and each app's own take its name.
func appRoutingRules(apps []appRoute) []string {
	appRouting.RLock()
	exceptions := appRouting.exceptions
	appExceptions := appRouting.appExceptions
	probe := appRouting.probeThroughVPN
	leakProtection := appRouting.leakProtection
	blockIPv6 := appRouting.blockIPv6
	blockTelemetry := appRouting.blockTelemetry
	appRouting.RUnlock()

	gate := apps
	if probe {
		gate = append(append([]appRoute{}, apps...), appRoute{name: appProbeName})
	}
	rules := []string{appRoutingRule(gate)}
	// Ahead of the exceptions: a DNS server in Russia is still a resolver
	// that sees every name the app asks for.
	if leakProtection {
		rules = append(rules, "OR,("+strings.Join(dohConditions, ",")+"),REJECT")
	}
	if blockIPv6 {
		rules = append(rules, "IP-CIDR6,::/0,REJECT,no-resolve")
	}
	if blockTelemetry {
		rules = append(rules, "OR,("+strings.Join(telemetryConditions, ",")+"),REJECT")
	}
	// With leak protection an exception sends only TCP direct: STUN and
	// other UDP keep to the profile's route.
	direct := func(condition string) string {
		if leakProtection {
			return "AND,((NOT,((NETWORK,UDP)))," + condition + "),DIRECT"
		}
		return strings.TrimSuffix(strings.TrimPrefix(condition, "("), ")") + ",DIRECT"
	}
	names := map[string]string{}
	for _, app := range apps {
		names[strings.ToLower(app.name)] = app.name
	}
	keys := make([]string, 0, len(appExceptions))
	for key := range appExceptions {
		keys = append(keys, key)
	}
	sort.Strings(keys)
	for _, key := range keys {
		name, chosen := names[key]
		conditions := appExceptions[key]
		if !chosen || len(conditions) == 0 {
			continue
		}
		condition := "(PROCESS-NAME," + name + ")," + anyOf(conditions)
		if leakProtection {
			condition = "(NOT,((NETWORK,UDP)))," + condition
		}
		rules = append(rules, "AND,("+condition+"),DIRECT")
	}
	switch len(exceptions) {
	case 0:
	case 1:
		// A lone condition is a rule of its own: (DOMAIN-SUFFIX,ru).
		rules = append(rules, direct(exceptions[0]))
	default:
		rules = append(rules, direct("(OR,("+strings.Join(exceptions, ",")+"))"))
	}
	return rules
}

// --- What the resolver attributed to each app ------------------------------

// AppRoutingMatch is one executable the core sent the way of a chosen app,
// and why: the app itself, a process it started, or a program in its folder.
type AppRoutingMatch struct {
	App         string `json:"app"`
	Path        string `json:"path"`
	Reason      string `json:"reason"`
	Connections int    `json:"connections"`
	LastSeen    int64  `json:"last-seen"`
}

const (
	appMatchSelf      = "self"
	appMatchChild     = "child"
	appMatchFolder    = "folder"
	appMatchPublisher = "publisher"
	appMatchPackage   = "package"
	// Per app, so a browser's renderers cannot grow the table without end.
	maxAppMatches = 128
)

var appMatches struct {
	sync.Mutex
	byApp map[string]map[string]*AppRoutingMatch
}

func resetAppRoutingMatches() {
	appMatches.Lock()
	appMatches.byApp = nil
	appMatches.Unlock()
}

func recordAppRoutingMatch(app, path, reason string) {
	if path == "" {
		return
	}
	key := strings.ToLower(path)
	appMatches.Lock()
	defer appMatches.Unlock()
	if appMatches.byApp == nil {
		appMatches.byApp = map[string]map[string]*AppRoutingMatch{}
	}
	matches := appMatches.byApp[app]
	if matches == nil {
		matches = map[string]*AppRoutingMatch{}
		appMatches.byApp[app] = matches
	}
	match := matches[key]
	if match == nil {
		if len(matches) >= maxAppMatches {
			return
		}
		match = &AppRoutingMatch{App: app, Path: path, Reason: reason}
		matches[key] = match
	}
	match.Connections++
	match.LastSeen = time.Now().UnixMilli()
}

func handleGetAppRoutingMatches() []AppRoutingMatch {
	appMatches.Lock()
	defer appMatches.Unlock()
	result := []AppRoutingMatch{}
	for _, matches := range appMatches.byApp {
		for _, match := range matches {
			result = append(result, *match)
		}
	}
	sort.Slice(result, func(i, j int) bool {
		if result[i].App != result[j].App {
			return result[i].App < result[j].App
		}
		return result[i].Connections > result[j].Connections
	})
	return result
}

func appRoutingRule(apps []appRoute) string {
	names := make([]string, 0, len(apps))
	seen := map[string]bool{}
	for _, app := range apps {
		key := strings.ToLower(app.name)
		if seen[key] {
			continue
		}
		seen[key] = true
		names = append(names, "(PROCESS-NAME,"+app.name+")")
	}
	condition := names[0]
	if len(names) > 1 {
		// NOT takes exactly one rule, OR at least two.
		condition = "(OR,(" + strings.Join(names, ",") + "))"
	}
	return "NOT,(" + condition + "),DIRECT"
}

// appRoutingFindProcessMode keeps an update from turning process lookup off
// under the gate, which would send every app DIRECT.
// appRoutingProbeName is the process name the Core's own checks carry: the
// gate's when they follow the chosen apps, mihomo's own otherwise.
func appRoutingProbeName() string {
	appRouting.RLock()
	defer appRouting.RUnlock()
	if appRouting.enabled && appRouting.probeThroughVPN {
		return appProbeName
	}
	return ""
}

func appRoutingFindProcessMode(mode process.FindProcessMode) process.FindProcessMode {
	if _, enabled := appRoutes(); enabled {
		return process.FindProcessAlways
	}
	return mode
}
