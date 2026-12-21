package main

import (
	"errors"
	"strings"
	"testing"
)

func TestFailureMessageDropsURLsAndBoundsLength(t *testing.T) {
	err := errors.New(`artifact upload failed: Put "https://storage.example/a?X-Amz-Signature=secret": EOF`)
	got := failureMessage(err)
	if strings.Contains(got, "secret") || strings.Contains(got, "storage.example") {
		t.Fatalf("message keeps the URL: %q", got)
	}
	if !strings.HasPrefix(got, "artifact upload failed: Put \"<url>") {
		t.Fatalf("message lost its text: %q", got)
	}

	long := failureMessage(errors.New(strings.Repeat("é", 2000)))
	if len(long) > 1024+len("…") || !strings.HasSuffix(long, "…") || !strings.HasPrefix(long, "éé") {
		t.Fatalf("long message not bounded: %d bytes", len(long))
	}
}
