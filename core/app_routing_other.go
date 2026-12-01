//go:build !windows

package core

import (
	"errors"
	"time"
)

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

func stableAppPath(string) string { return "" }

func setProcessTracking(bool, time.Duration) {}

func autoTimeZone() bool { return false }

func describePrograms([]string) map[string]programInfo { return map[string]programInfo{} }

func routedRunning() []map[string]any { return []map[string]any{} }

func killPrograms([]string) []string { return []string{} }

func killSwitchPrograms(args killSwitchExpandArgs) []string { return args.Programs }

func coreElevated() bool { return false }

func currentTimeZone() (string, error) { return "", errNoTimeZone }

func setTimeZone(string) error { return errNoTimeZone }

var errNoTimeZone = errors.New("the time zone is set on Windows only")
