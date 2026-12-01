//go:build !windows

package core

// Only Windows resolves a connection's process tree; elsewhere the gate
// matches a chosen app by its own executable name. Android picks apps through
// its VPN service instead and keeps its own package resolver.
func installAppRoutingResolver(bool) {}

func helperFolder(string) string { return "" }
