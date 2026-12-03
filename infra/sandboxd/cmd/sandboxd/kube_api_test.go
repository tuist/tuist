package main

import "testing"

func TestKubeAPIServiceEndpoint(t *testing.T) {
	t.Setenv("KUBERNETES_SERVICE_HOST", "10.128.0.1")
	t.Setenv("KUBERNETES_SERVICE_PORT", "443")
	if got, ok := kubeAPIServiceEndpoint(); !ok || got.String() != "10.128.0.1:443" {
		t.Fatalf("got %v %v", got, ok)
	}
	for _, env := range [][2]string{{"", "443"}, {"10.128.0.1", ""}, {"fd00::1", "443"}, {"10.128.0.1", "70000"}} {
		t.Setenv("KUBERNETES_SERVICE_HOST", env[0])
		t.Setenv("KUBERNETES_SERVICE_PORT", env[1])
		if _, ok := kubeAPIServiceEndpoint(); ok {
			t.Fatalf("%v: want no endpoint", env)
		}
	}
}
