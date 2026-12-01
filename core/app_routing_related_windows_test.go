//go:build windows

package core

import "testing"

func TestAppRoutingStablePathSurvivesUpdates(t *testing.T) {
	cases := [][2]string{
		{`C:\Users\a\AppData\Local\Discord\app-1.0.9180\Discord.exe`, `C:\Users\a\AppData\Local\Discord\app-1.0.9181\Discord.exe`},
		{`C:\Program Files\WindowsApps\OpenAI.ChatGPT-Desktop_1.2025.1.0_x64__2p2nqsd0c76g0\app\ChatGPT.exe`, `C:\Program Files\WindowsApps\OpenAI.ChatGPT-Desktop_1.2025.9.3_x64__2p2nqsd0c76g0\app\ChatGPT.exe`},
	}
	for _, c := range cases {
		if stableAppPath(c[0]) != stableAppPath(c[1]) {
			t.Errorf("%q and %q differ: %q, %q", c[0], c[1], stableAppPath(c[0]), stableAppPath(c[1]))
		}
	}
}

func TestAppRoutingRelatedStorePackage(t *testing.T) {
	route, _ := newAppRoute(`C:\Program Files\WindowsApps\OpenAI.ChatGPT-Desktop_1.2025.1.0_x64__2p2nqsd0c76g0\app\ChatGPT.exe`)
	apps := []appRoute{route}
	if name, ok := relatedPackage(apps, `C:\Program Files\WindowsApps\OpenAI.CodexPrimaryRuntime_0.1.0.0_x64__2p2nqsd0c76g0\node.exe`); !ok || name != "ChatGPT.exe" {
		t.Errorf("Codex runtime = %q, %v; want ChatGPT.exe's", name, ok)
	}
	if _, ok := relatedPackage(apps, `C:\Program Files\WindowsApps\Other.App_1.0.0.0_x64__2p2nqsd0c76g0\x.exe`); ok {
		t.Error("another vendor's package counted as related")
	}
	if _, ok := relatedPackage(apps, `C:\Tools\node.exe`); ok {
		t.Error("a program outside WindowsApps counted as related")
	}
}

func TestAppRoutingBrowsersAreNotHelpers(t *testing.T) {
	if !isStandaloneProgram(`C:\Program Files\BraveSoftware\Brave-Browser\Application\brave.exe`) {
		t.Error("Brave counted as a helper")
	}
	if isStandaloneProgram(`C:\Program Files (x86)\Microsoft\EdgeWebView\Application\msedgewebview2.exe`) {
		t.Error("WebView2 counted as a standalone program")
	}
}
