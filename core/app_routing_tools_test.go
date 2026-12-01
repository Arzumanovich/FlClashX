package core

import (
	"encoding/binary"
	"net/netip"
	"testing"
)

func TestAppRoutingProtectionRulesParse(t *testing.T) {
	t.Cleanup(func() { handleSetAppRouting(AppRoutingParams{}) })
	handleSetAppRouting(AppRoutingParams{
		Enable:          true,
		Apps:            []string{"chrome.exe", "Telegram.exe"},
		Exceptions:      []string{".ru", "10.0.0.0/8"},
		AppExceptions:   map[string][]string{"Telegram.exe": {"vk.com"}},
		ProbeThroughVPN: true,
		LeakProtection:  true,
		BlockIPv6:       true,
		BlockTelemetry:  true,
	})
	apps, _ := appRoutes()
	rules := appRoutingRules(apps)
	want := "NOT,((OR,((PROCESS-NAME,chrome.exe),(PROCESS-NAME,Telegram.exe),(PROCESS-NAME," + appProbeName + ")))),DIRECT"
	if rules[0] != want {
		t.Errorf("gate = %q, want %q", rules[0], want)
	}
	if len(rules) != 6 {
		t.Errorf("rules = %q, want the gate, three blocks and two exceptions", rules)
	}
	for _, line := range rules {
		if _, err := parseRuleLine(line); err != nil {
			t.Errorf("mihomo rejected %q: %v", line, err)
		}
	}
	if name := appRoutingProbeName(); name != appProbeName {
		t.Errorf("probe name = %q, want %q", name, appProbeName)
	}
	metadata, err := probeMetadata("ipinfo.io:443")
	if err != nil || metadata.Process != appProbeName {
		t.Errorf("probe metadata process = %v, %v; want the gate's name", metadata, err)
	}
}

func TestAppRoutingProbeKeepsMihomoNameWhenOff(t *testing.T) {
	t.Cleanup(func() { handleSetAppRouting(AppRoutingParams{}) })
	handleSetAppRouting(AppRoutingParams{Enable: true, Apps: []string{"Telegram.exe"}})
	if name := appRoutingProbeName(); name != "" {
		t.Errorf("probe name = %q with the option off", name)
	}
}

func TestAppRoutingStunResponseParses(t *testing.T) {
	transaction := []byte("abcdefghijkl")
	packet := make([]byte, 20+12)
	binary.BigEndian.PutUint16(packet[0:], stunBindingResp)
	binary.BigEndian.PutUint16(packet[2:], 12)
	binary.BigEndian.PutUint32(packet[4:], stunMagicCookie)
	copy(packet[8:], transaction)
	attr := packet[20:]
	binary.BigEndian.PutUint16(attr[0:], stunXorMapped)
	binary.BigEndian.PutUint16(attr[2:], 8)
	attr[5] = 0x01
	ip := netip.MustParseAddr("203.0.113.7").As4()
	cookie := make([]byte, 4)
	binary.BigEndian.PutUint32(cookie, stunMagicCookie)
	for i := range ip {
		attr[8+i] = ip[i] ^ cookie[i]
	}
	got, ok := parseStunResponse(packet, transaction)
	if !ok || got.String() != "203.0.113.7" {
		t.Errorf("parseStunResponse = %v, %v", got, ok)
	}
	if _, ok := parseStunResponse(packet, []byte("other-txid!!")); ok {
		t.Error("a response to another transaction was accepted")
	}
}
