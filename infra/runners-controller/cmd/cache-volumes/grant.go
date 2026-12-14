package main

import (
	"context"
	"encoding/json"
	"errors"
	"net/http"
	"time"
)

type grantRequest struct {
	PodName string `json:"pod_name"`
	PodUID  string `json:"pod_uid"`
}

// serveGrant answers a runner's job-started hook with the cache-signing grant
// for the job GitHub actually runs on the pod. GitHub hands a JIT runner any
// queued job its labels match, so only the server's executed binding says
// whether the job is trusted. It waits for that binding within the pod's shared
// execution wait. 200 carries the grant, or none for a job that gets none (not
// 404, which an agent without this endpoint answers); any other answer means
// the agent could not tell.
func (a *agent) serveGrant(w http.ResponseWriter, r *http.Request) {
	asked := time.Now()
	var input grantRequest
	if err := json.NewDecoder(http.MaxBytesReader(w, r.Body, 4096)).Decode(&input); err != nil {
		http.Error(w, "invalid request", http.StatusBadRequest)
		return
	}
	ctx, cancel := context.WithDeadline(r.Context(), asked.Add(checkoutAcquireBudget))
	defer cancel()
	if !a.runnerPod(ctx, r, input.PodName, input.PodUID) {
		http.Error(w, "unavailable", http.StatusForbidden)
		return
	}
	body, _ := json.Marshal(map[string]any{"pod_name": input.PodName, "pod_uid": input.PodUID, "node_name": a.node})
	var grant struct {
		Grant string `json:"cache_signing_grant"`
	}
	err := a.allocate(ctx, a.serverURL("/grant"), input.PodUID, asked, body, &grant)
	if errors.Is(err, errNotFound) {
		grant.Grant, err = "", nil
	}
	if err != nil {
		http.Error(w, "unavailable", http.StatusServiceUnavailable)
		return
	}
	w.Header().Set("Content-Type", "application/json")
	w.Header().Set("Cache-Control", "no-store")
	_ = json.NewEncoder(w).Encode(grant)
}
