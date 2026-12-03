package config

import (
	"slices"
	"testing"
)

func TestIPv6EndpointConfiguration(t *testing.T) {
	server := ServerConfig{Host: "::1", Port: 8000}
	if got := server.Addr(); got != "[::1]:8000" {
		t.Fatalf("signaling listener address = %q", got)
	}
	redis := RedisConfig{Host: "[::1]", Port: 6379}
	if got := redis.Addr(); got != "[::1]:6379" {
		t.Fatalf("Redis address = %q", got)
	}

	const urls = "stun:[2001:db8::1]:3478, stun:relay.example:3478"
	if got := splitAndTrim(urls); !slices.Equal(got, []string{"stun:[2001:db8::1]:3478", "stun:relay.example:3478"}) {
		t.Fatalf("STUN addresses = %v", got)
	}
	const turn = "turn:[2001:db8::2]:3478?transport=udp"
	groups, err := parseAdditionalTurnRelays(`[{"urls":["` + turn + `"],"auth_secret":"test-only"}]`)
	if err != nil || len(groups) != 1 || !slices.Equal(groups[0].URLs, []string{turn}) {
		t.Fatalf("bracketed TURN address not preserved: %v", err)
	}
	if validTurnURL("turn:2001:db8::2:3478?transport=udp") {
		t.Fatal("accepted an IPv6 literal without URI brackets")
	}
}
