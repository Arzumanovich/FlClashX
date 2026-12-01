//go:build !windows

package core

// Only Windows resolves a connection's process tree; elsewhere the gate
// matches a chosen app by its own executable name. Android picks apps through
// its VPN service instead and keeps its own package resolver.
func installAppRoutingResolver(bool) {}

func helperFolder(string) string { return "" }

type runningAppsParams struct {
	Signatures bool `json:"signatures"`
}

type killSwitchParams struct {
	Programs []string `json:"programs"`
}

// The running-program list and the kill switch are Windows tools.
func handleGetRunningApps(runningAppsParams) []map[string]any { return []map[string]any{} }

func handleApplyKillSwitch(killSwitchParams) bool { return false }
