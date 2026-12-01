package core

import (
	"context"
	"encoding/json"
	"strings"
	"time"
)

// Where a chosen app really comes out: the core follows its rules as the
// app's own connection would (its process name included, so the app routing
// gate and exceptions apply), asks an address echo through that route, and
// asks the same of DIRECT for comparison.

type AppExitParams struct {
	// The app's executable path, or its name.
	App string `json:"app"`
}

type AppExit struct {
	Proxy   string   `json:"proxy"`
	Chains  []string `json:"chains"`
	IP      string   `json:"ip"`
	Country string   `json:"country"`
	City    string   `json:"city"`
	Org     string   `json:"org"`

	DirectIP      string `json:"direct-ip"`
	DirectCountry string `json:"direct-country"`

	Error string `json:"error"`
}

const (
	appExitEcho    = "https://ipinfo.io/json"
	appExitHost    = "ipinfo.io:443"
	appExitTimeout = 10 * time.Second
)

type addressEcho struct {
	IP      string `json:"ip"`
	Country string `json:"country"`
	City    string `json:"city"`
	Org     string `json:"org"`
}

func echoThrough(proxyName string) (*ProbeResult, addressEcho, bool) {
	result := runProbe(context.Background(), probeRequest{
		url:       appExitEcho,
		proxyName: proxyName,
		timeout:   appExitTimeout,
		maxBody:   16 * 1024,
	})
	var echo addressEcho
	if result == nil || result.Error != "" || result.StatusCode != 200 {
		return result, echo, false
	}
	if json.Unmarshal([]byte(result.Body), &echo) != nil || echo.IP == "" {
		return result, echo, false
	}
	return result, echo, true
}

func handleCheckAppExit(params AppExitParams) *AppExit {
	exit := &AppExit{Chains: []string{}}
	route, ok := newAppRoute(params.App)
	if !ok {
		exit.Error = "unknown app"
		return exit
	}
	metadata, err := probeMetadata(appExitHost)
	if err != nil {
		exit.Error = err.Error()
		return exit
	}
	metadata.Host = strings.Split(appExitHost, ":")[0]
	metadata.Process = route.name
	metadata.ProcessPath = params.App
	proxy, err := resolveRoute(metadata)
	if err != nil || proxy == nil {
		exit.Error = "the route cannot be followed"
		if err != nil {
			exit.Error = err.Error()
		}
		return exit
	}
	exit.Proxy = proxy.Name()

	direct := make(chan addressEcho, 1)
	go func() {
		_, echo, _ := echoThrough("DIRECT")
		direct <- echo
	}()

	result, echo, ok := echoThrough(proxy.Name())
	if result != nil && len(result.Chains) > 0 {
		exit.Chains = result.Chains
	}
	if ok {
		exit.IP, exit.Country, exit.City, exit.Org = echo.IP, echo.Country, echo.City, echo.Org
	} else if result != nil && result.Message != "" {
		exit.Error = result.Message
	} else {
		exit.Error = "no answer through " + proxy.Name()
	}
	own := <-direct
	exit.DirectIP, exit.DirectCountry = own.IP, own.Country
	return exit
}
