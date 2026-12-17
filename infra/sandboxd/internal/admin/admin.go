// Package admin is the unauthenticated bring-up HTTP API (ADMIN_ADDR). It
// exposes the same operations as the server WebSocket as plain JSON.
package admin

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"log/slog"
	"net/http"
	"sync"
	"time"

	"github.com/tuist/tuist/infra/sandboxd/pkg/protocol"
	"github.com/tuist/tuist/infra/sandboxd/internal/safepath"
	"github.com/tuist/tuist/infra/sandboxd/internal/sandbox"
	"github.com/tuist/tuist/infra/sandboxd/internal/template"
)

type Backend interface {
	sandbox.Operations
	List() []protocol.SandboxInfo
	Templates() []protocol.TemplateInfo
	BuildTemplate(ctx context.Context, name, tag string, shape template.Shape) error
	InstallTemplate(ctx context.Context, args protocol.InstallTemplateArgs) (protocol.InstallTemplateResult, error)
}

type createRequest struct {
	ID          string `json:"id"`
	Template    string `json:"template"`
	TemplateTag string `json:"template_tag"`
	VCPUs       int    `json:"vcpus"`
	MemoryMB    int    `json:"memory_mb"`
	// MemoryRequestMB is protocol.CreateArgs.MemoryRequestMB.
	MemoryRequestMB int    `json:"memory_request_mb"`
	WorkspaceGB     int    `json:"workspace_gb"`
	Hostname        string `json:"hostname"`
	// FromDiskSnapshot and CacheImage are protocol.CreateArgs' fields of
	// the same names.
	FromDiskSnapshot string `json:"from_disk_snapshot"`
	CacheImage       string `json:"cache_image"`
	// FromArchive is protocol.CreateArgs' field of the same name.
	FromArchive *protocol.ArchiveSource `json:"from_archive"`
}

type archiveDisksRequest struct {
	PartSize int64    `json:"part_size"`
	PartURLs []string `json:"part_urls"`
}

type pauseRequest struct {
	SyncDisks bool `json:"sync_disks"`
}

type saveDisksRequest struct {
	SnapshotID string `json:"snapshot_id"`
	Memory     bool   `json:"memory"`
}

type execRequest struct {
	Cmd       []string          `json:"cmd"`
	Env       map[string]string `json:"env"`
	Cwd       string            `json:"cwd"`
	TimeoutMs int64             `json:"timeout_ms"`
}

type execResponse struct {
	Stdout     string `json:"stdout"`
	Stderr     string `json:"stderr"`
	ExitCode   int    `json:"exit_code"`
	DurationMs int64  `json:"duration_ms"`
}

// installRequest is protocol.InstallTemplateArgs without the name and tag,
// which the path carries.
type installRequest struct {
	Image       string                     `json:"image"`
	Artifact    *protocol.TemplateArtifact `json:"artifact"`
	RootfsBytes int64                      `json:"rootfs_bytes"`
}

type buildRequest struct {
	VCPUs    int `json:"vcpus"`
	MemoryMB int `json:"memory_mb"`
}

func NewHandler(backend Backend, log *slog.Logger) http.Handler {
	if log == nil {
		log = slog.Default()
	}
	h := &handler{backend: backend, log: log}
	mux := http.NewServeMux()
	mux.HandleFunc("GET /healthz", func(w http.ResponseWriter, _ *http.Request) { w.WriteHeader(http.StatusOK) })
	mux.HandleFunc("GET /v1/sandboxes", h.list)
	mux.HandleFunc("POST /v1/sandboxes", h.create)
	mux.HandleFunc("GET /v1/sandboxes/{id}", h.status)
	mux.HandleFunc("POST /v1/sandboxes/{id}/pause", h.pause)
	mux.HandleFunc("POST /v1/sandboxes/{id}/resume", h.resume)
	mux.HandleFunc("POST /v1/sandboxes/{id}/save_disks", h.saveDisks)
	mux.HandleFunc("POST /v1/disk_snapshots/{id}/archive", h.archiveDisks)
	mux.HandleFunc("POST /v1/sandboxes/{id}/delete", h.delete)
	mux.HandleFunc("DELETE /v1/sandboxes/{id}", h.delete)
	mux.HandleFunc("POST /v1/sandboxes/{id}/exec", h.exec)
	mux.HandleFunc("POST /v1/sandboxes/{id}/worker/start", h.startWorker)
	mux.HandleFunc("POST /v1/sandboxes/{id}/worker/stop", h.stopWorker)
	mux.HandleFunc("GET /v1/templates", h.templates)
	mux.HandleFunc("POST /v1/templates/{name}/{tag}/build", h.build)
	mux.HandleFunc("POST /v1/templates/{name}/{tag}/install", h.install)
	return mux
}

type handler struct {
	backend Backend
	log     *slog.Logger
}

func writeJSON(w http.ResponseWriter, status int, v any) {
	w.Header().Set("Content-Type", "application/json")
	w.WriteHeader(status)
	_ = json.NewEncoder(w).Encode(v)
}

func writeError(w http.ResponseWriter, err error) {
	status := http.StatusInternalServerError
	switch {
	case errors.Is(err, sandbox.ErrNotFound):
		status = http.StatusNotFound
	case errors.Is(err, sandbox.ErrAlreadyExists), errors.Is(err, sandbox.ErrBusy), errors.Is(err, sandbox.ErrNotRunning),
		errors.Is(err, sandbox.ErrNotPaused), errors.Is(err, sandbox.ErrNoWorker), errors.Is(err, sandbox.ErrWorkerRunning):
		status = http.StatusConflict
	case errors.Is(err, errBadRequest), errors.Is(err, sandbox.ErrCacheImage):
		status = http.StatusBadRequest
	}
	writeJSON(w, status, map[string]string{"error": err.Error()})
}

var errBadRequest = errors.New("bad request")

func decode(r *http.Request, v any) error {
	if r.Body == nil {
		return nil
	}
	dec := json.NewDecoder(http.MaxBytesReader(nil, r.Body, 4<<20))
	if err := dec.Decode(v); err != nil {
		if errors.Is(err, errEOF()) {
			return nil
		}
		return fmt.Errorf("%w: %v", errBadRequest, err)
	}
	return nil
}

func errEOF() error { return errEOFValue }

var errEOFValue = errors.New("EOF")

// segment reads a path parameter that names a sandbox or template and
// rejects anything that is not a plain identifier.
func segment(w http.ResponseWriter, r *http.Request, name string) (string, bool) {
	value, err := safepath.Segment(r.PathValue(name))
	if err != nil {
		writeJSON(w, http.StatusBadRequest, map[string]any{"error": fmt.Sprintf("%s: %v", name, err)})
		return "", false
	}
	return value, true
}

func (h *handler) list(w http.ResponseWriter, r *http.Request) {
	writeJSON(w, http.StatusOK, map[string]any{"sandboxes": h.backend.List()})
}

func (h *handler) create(w http.ResponseWriter, r *http.Request) {
	var req createRequest
	if err := decode(r, &req); err != nil {
		writeError(w, err)
		return
	}
	id := req.ID
	if id == "" {
		id = newID()
	}
	if _, err := safepath.Segment(id); err != nil {
		writeJSON(w, http.StatusBadRequest, map[string]any{"error": fmt.Sprintf("id: %v", err)})
		return
	}
	for field, value := range map[string]string{"template": req.Template, "template_tag": req.TemplateTag, "from_disk_snapshot": req.FromDiskSnapshot, "cache_image": req.CacheImage} {
		if value == "" {
			continue
		}
		if _, err := safepath.Segment(value); err != nil {
			writeJSON(w, http.StatusBadRequest, map[string]any{"error": fmt.Sprintf("%s: %v", field, err)})
			return
		}
	}
	res, err := h.backend.Create(r.Context(), protocol.CreateArgs{
		SandboxID: id, Template: req.Template, TemplateTag: req.TemplateTag, VCPUs: req.VCPUs,
		MemoryMB: req.MemoryMB, MemoryRequestMB: req.MemoryRequestMB, WorkspaceGB: req.WorkspaceGB, Hostname: req.Hostname,
		FromDiskSnapshot: req.FromDiskSnapshot, CacheImage: req.CacheImage, FromArchive: req.FromArchive,
	})
	if err != nil {
		writeError(w, err)
		return
	}
	writeJSON(w, http.StatusCreated, map[string]any{"id": id, "boot_ms": res.BootMs, "memory_restored": res.MemoryRestored})
}

func (h *handler) status(w http.ResponseWriter, r *http.Request) {
	id, ok := segment(w, r, "id")
	if !ok {
		return
	}
	info, err := h.backend.Status(r.Context(), id)
	if err != nil {
		writeError(w, err)
		return
	}
	writeJSON(w, http.StatusOK, info)
}

func (h *handler) pause(w http.ResponseWriter, r *http.Request) {
	id, ok := segment(w, r, "id")
	if !ok {
		return
	}
	// A bodyless pause stays valid: the lifecycle scripts send none.
	var req pauseRequest
	if r.ContentLength != 0 {
		if err := decode(r, &req); err != nil {
			writeError(w, err)
			return
		}
	}
	res, err := h.backend.PauseWith(r.Context(), protocol.PauseArgs{SandboxID: id, SyncDisks: req.SyncDisks})
	if err != nil {
		writeError(w, err)
		return
	}
	writeJSON(w, http.StatusOK, res)
}

func (h *handler) saveDisks(w http.ResponseWriter, r *http.Request) {
	id, ok := segment(w, r, "id")
	if !ok {
		return
	}
	var req saveDisksRequest
	if err := decode(r, &req); err != nil {
		writeError(w, err)
		return
	}
	if _, err := safepath.Segment(req.SnapshotID); err != nil {
		writeJSON(w, http.StatusBadRequest, map[string]any{"error": fmt.Sprintf("snapshot_id: %v", err)})
		return
	}
	res, err := h.backend.SaveDisks(r.Context(), protocol.SaveDisksArgs{SandboxID: id, SnapshotID: req.SnapshotID, Memory: req.Memory})
	if err != nil {
		writeError(w, err)
		return
	}
	writeJSON(w, http.StatusOK, res)
}

func (h *handler) archiveDisks(w http.ResponseWriter, r *http.Request) {
	id, ok := segment(w, r, "id")
	if !ok {
		return
	}
	var req archiveDisksRequest
	if err := decode(r, &req); err != nil {
		writeError(w, err)
		return
	}
	res, err := h.backend.ArchiveDisks(r.Context(), protocol.ArchiveDisksArgs{SnapshotID: id, PartSize: req.PartSize, PartURLs: req.PartURLs})
	if err != nil {
		writeError(w, err)
		return
	}
	writeJSON(w, http.StatusOK, res)
}

func (h *handler) resume(w http.ResponseWriter, r *http.Request) {
	id, ok := segment(w, r, "id")
	if !ok {
		return
	}
	res, err := h.backend.Resume(r.Context(), id)
	if err != nil {
		writeError(w, err)
		return
	}
	writeJSON(w, http.StatusOK, res)
}

func (h *handler) delete(w http.ResponseWriter, r *http.Request) {
	id, ok := segment(w, r, "id")
	if !ok {
		return
	}
	if err := h.backend.Delete(r.Context(), id); err != nil {
		writeError(w, err)
		return
	}
	writeJSON(w, http.StatusOK, map[string]any{})
}

func (h *handler) exec(w http.ResponseWriter, r *http.Request) {
	id, ok := segment(w, r, "id")
	if !ok {
		return
	}
	var req execRequest
	if err := decode(r, &req); err != nil {
		writeError(w, err)
		return
	}
	if len(req.Cmd) == 0 {
		writeError(w, fmt.Errorf("%w: cmd is required", errBadRequest))
		return
	}
	var mu sync.Mutex
	var stdout, stderr bytes.Buffer
	res, err := h.backend.Exec(r.Context(), protocol.ExecArgs{SandboxID: id, Cmd: req.Cmd, Env: req.Env, Cwd: req.Cwd, TimeoutMs: req.TimeoutMs},
		func(stream string, data []byte) {
			mu.Lock()
			defer mu.Unlock()
			if stream == "stderr" {
				stderr.Write(data)
			} else {
				stdout.Write(data)
			}
		})
	if err != nil {
		writeError(w, err)
		return
	}
	mu.Lock()
	defer mu.Unlock()
	writeJSON(w, http.StatusOK, execResponse{Stdout: stdout.String(), Stderr: stderr.String(), ExitCode: res.ExitCode, DurationMs: res.DurationMs})
}

func (h *handler) startWorker(w http.ResponseWriter, r *http.Request) {
	id, ok := segment(w, r, "id")
	if !ok {
		return
	}
	var req struct {
		Env map[string]string `json:"env"`
	}
	if err := decode(r, &req); err != nil {
		writeError(w, err)
		return
	}
	res, err := h.backend.StartWorker(r.Context(), protocol.StartWorkerArgs{SandboxID: id, Env: req.Env})
	if err != nil {
		writeError(w, err)
		return
	}
	writeJSON(w, http.StatusOK, res)
}

func (h *handler) stopWorker(w http.ResponseWriter, r *http.Request) {
	id, ok := segment(w, r, "id")
	if !ok {
		return
	}
	if err := h.backend.StopWorker(r.Context(), id); err != nil {
		writeError(w, err)
		return
	}
	writeJSON(w, http.StatusOK, map[string]any{})
}

func (h *handler) templates(w http.ResponseWriter, r *http.Request) {
	writeJSON(w, http.StatusOK, map[string]any{"templates": h.backend.Templates()})
}

// install is the server's install_template: from a template image or from an
// account image artifact.
func (h *handler) install(w http.ResponseWriter, r *http.Request) {
	name, ok := segment(w, r, "name")
	if !ok {
		return
	}
	tag, ok := segment(w, r, "tag")
	if !ok {
		return
	}
	var req installRequest
	if err := decode(r, &req); err != nil {
		writeError(w, err)
		return
	}
	res, err := h.backend.InstallTemplate(r.Context(), protocol.InstallTemplateArgs{
		Name: name, Tag: tag, Image: req.Image, Artifact: req.Artifact, RootfsBytes: req.RootfsBytes,
	})
	if err != nil {
		writeError(w, err)
		return
	}
	writeJSON(w, http.StatusOK, res)
}

func (h *handler) build(w http.ResponseWriter, r *http.Request) {
	name, ok := segment(w, r, "name")
	if !ok {
		return
	}
	tag, ok := segment(w, r, "tag")
	if !ok {
		return
	}
	var req buildRequest
	if err := decode(r, &req); err != nil {
		writeError(w, err)
		return
	}
	shape := template.Shape{VCPUs: req.VCPUs, MemoryMB: req.MemoryMB}
	if err := shape.Validate(); err != nil {
		writeError(w, fmt.Errorf("%w: %v", errBadRequest, err))
		return
	}
	started := time.Now()
	if err := h.backend.BuildTemplate(r.Context(), name, tag, shape); err != nil {
		writeError(w, err)
		return
	}
	writeJSON(w, http.StatusOK, map[string]any{"shape": shape.String(), "build_ms": time.Since(started).Milliseconds()})
}
