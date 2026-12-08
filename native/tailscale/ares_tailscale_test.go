package main

import (
	"encoding/json"
	"net/netip"
	"testing"

	"tailscale.com/ipn/ipnstate"
)

func TestControlURLValidation(t *testing.T) {
	valid := []string{"", "https://headscale.example", "http://127.0.0.1:8080"}
	for _, value := range valid {
		if !validControlURL(value) {
			t.Errorf("valid control URL rejected: %q", value)
		}
	}
	invalid := []string{
		"example.com", "file:///tmp/state", "https://user:password@example.com",
		"https://example.com/path?auth=secret", "https://example.com/#secret",
	}
	for _, value := range invalid {
		if validControlURL(value) {
			t.Errorf("unsafe control URL accepted: %q", value)
		}
	}
}

func TestInvalidStartFailsWithoutRetainingConfiguration(t *testing.T) {
	const secret = "tskey-unit-test-must-not-leak"
	result := start("", secret, "https://headscale.example", "ares-test", false)
	if result.OK || result.Error != "invalid_configuration" {
		t.Fatalf("unexpected result: %#v", result)
	}
	encoded, err := json.Marshal(result)
	if err != nil {
		t.Fatal(err)
	}
	if string(encoded) == secret || containsSecret(encoded, secret) {
		t.Fatalf("auth key crossed result boundary: %s", encoded)
	}
	processNode.Lock()
	defer processNode.Unlock()
	if processNode.server != nil || processNode.proxy != nil || processNode.cred != "" {
		t.Fatal("invalid start retained process state")
	}
}

func containsSecret(encoded []byte, secret string) bool {
	for i := 0; i+len(secret) <= len(encoded); i++ {
		if string(encoded[i:i+len(secret)]) == secret {
			return true
		}
	}
	return false
}

func TestStatusContainsOnlyStateAndTailscaleIPs(t *testing.T) {
	st := &ipnstate.Status{
		BackendState: "Running",
		TailscaleIPs: []netip.Addr{
			netip.MustParseAddr("100.64.0.1"),
			netip.MustParseAddr("fd7a:115c:a1e0::1"),
		},
	}
	encoded, err := json.Marshal(statusFrom(st))
	if err != nil {
		t.Fatal(err)
	}
	want := `{"ok":true,"state":"Running","tailscale_ips":["100.64.0.1","fd7a:115c:a1e0::1"]}`
	if string(encoded) != want {
		t.Fatalf("unexpected status\ngot:  %s\nwant: %s", encoded, want)
	}
}

func TestProxyCredentialsAreRandomAndFullLength(t *testing.T) {
	first, err := randomCredential()
	if err != nil {
		t.Fatal(err)
	}
	second, err := randomCredential()
	if err != nil {
		t.Fatal(err)
	}
	if len(first) != 64 || len(second) != 64 || first == second {
		t.Fatal("proxy credentials are not independent 256-bit values")
	}
}
