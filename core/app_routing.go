package core

import (
	"path/filepath"
	"strings"
	"sync"

	"github.com/metacubex/mihomo/component/process"
	"github.com/metacubex/mihomo/config"
	"github.com/metacubex/mihomo/log"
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
}

type appRoute struct {
	// The executable's file name, as PROCESS-NAME rules compare it.
	name string
	// Its full path, lower case; empty when the host gave only a name.
	path string
	// The folder whose executables count as the app's own helpers; empty when
	// that folder is shared (system folders, drive roots).
	folder string
}

var appRouting struct {
	sync.RWMutex
	enabled bool
	apps    []appRoute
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
	appRouting.Lock()
	appRouting.enabled = params.Enable && len(apps) > 0
	appRouting.apps = apps
	enabled := appRouting.enabled
	appRouting.Unlock()
	installAppRoutingResolver(enabled)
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
	return appRoute{name: name, path: path, folder: helperFolder(path)}, true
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
	raw.Rule = append([]string{appRoutingRule(apps)}, raw.Rule...)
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
func appRoutingFindProcessMode(mode process.FindProcessMode) process.FindProcessMode {
	if _, enabled := appRoutes(); enabled {
		return process.FindProcessAlways
	}
	return mode
}
