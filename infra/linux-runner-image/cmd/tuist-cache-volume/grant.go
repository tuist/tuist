package main

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"net/http"
	"os"
	"regexp"
	"time"
)

// grantBudget covers the host's wait for GitHub to report the job (15 s) and
// the request around it.
const grantBudget = 20 * time.Second

// A compact JWS, as the server signs it, of at most 8 KiB.
var grantPattern = regexp.MustCompile(`\A[A-Za-z0-9_.-]+\z`)

// requestGrant asks the host for the cache-signing grant of the job GitHub runs
// on this runner, which the server signs only for a job of the repository itself
// (never a fork's pull request). An empty grant means the job gets none; an
// error means the host could not say.
func requestGrant(endpoint, podName, podUID string) (string, error) {
	if endpoint == "" {
		return "", errors.New("cache volumes disabled")
	}
	ctx, cancel := context.WithTimeout(context.Background(), grantBudget)
	defer cancel()
	client, err := newCacheHTTPClient(grantBudget)
	if err != nil {
		return "", err
	}
	defer client.CloseIdleConnections()
	body, _ := json.Marshal(map[string]any{"pod_name": podName, "pod_uid": podUID})
	req, err := http.NewRequestWithContext(ctx, http.MethodPost, endpoint+"/grant", bytes.NewReader(body))
	if err != nil {
		return "", cacheRequestError{err}
	}
	req.Header.Set("Content-Type", "application/json")
	var result struct {
		Grant string `json:"cache_signing_grant"`
	}
	if err := requestJSON(client, req, &result); err != nil {
		return "", err
	}
	if result.Grant != "" && (len(result.Grant) > 8192 || !grantPattern.MatchString(result.Grant)) {
		return "", errors.New("invalid grant")
	}
	return result.Grant, nil
}

// grant prints the grant for the job-started hook to publish; it prints nothing
// for a job that gets none and fails when the host could not say.
func grant() int {
	value, err := requestGrant(os.Getenv("TUIST_CACHE_VOLUME_URL"), os.Getenv("TUIST_CACHE_VOLUME_POD"), os.Getenv("TUIST_CACHE_VOLUME_UID"))
	if err != nil {
		return 1
	}
	if value != "" {
		os.Stdout.WriteString(value + "\n")
	}
	return 0
}
