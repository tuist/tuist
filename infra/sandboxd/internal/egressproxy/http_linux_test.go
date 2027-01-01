package egressproxy

import (
	"strings"
	"testing"
)

func TestSiteName(t *testing.T) {
	for name, want := range map[string]string{
		"API.Example.com.":                "api.example.com",
		"foo-._x.example.com":             "foo-._x.example.com",
		"[2001:db8::1]":                   "[2001:db8::1]",
		strings.Repeat("a", 249) + ".com": strings.Repeat("a", 249) + ".com", // 253, the longest.
		strings.Repeat("a", 250) + ".com": "",
		"a\u0001b.example.com":            "",
		"a<b.example.com":                 "",
	} {
		if got := siteName(name); got != want {
			t.Errorf("siteName(%q) = %q, want %q", name, got, want)
		}
	}
}
