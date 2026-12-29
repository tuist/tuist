package macosandbox

import (
	"context"
	"encoding/json"
	"fmt"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"testing"
	"time"

	"github.com/coder/websocket"
	"github.com/tuist/tuist/infra/sandboxd/pkg/protocol"
	"github.com/tuist/tuist/infra/sandboxd/pkg/server"
	"github.com/tuist/tuist/infra/tart-kubelet/internal/tart"
	authenticationv1 "k8s.io/api/authentication/v1"
	corev1 "k8s.io/api/core/v1"
	apierrors "k8s.io/apimachinery/pkg/api/errors"
	metav1 "k8s.io/apimachinery/pkg/apis/meta/v1"
	"k8s.io/apimachinery/pkg/runtime"
	"k8s.io/apimachinery/pkg/types"
	"k8s.io/client-go/kubernetes/fake"
	ktesting "k8s.io/client-go/testing"
)

func TestUnjournaledVMBlocksCIWithoutControlPod(t *testing.T) {
	capacity, node, _ := capacityFixture()
	s := &Service{Kube: capacity.Kube, Node: node.Name, Root: t.TempDir()}
	orphan := filepath.Join(s.Root, "tart", "vms", "sbx-orphan")
	if err := os.MkdirAll(orphan, 0700); err != nil {
		t.Fatal(err)
	}
	var controlUID string
	var cancel context.CancelFunc
	ctx := context.Background()
	if err := s.tick(ctx, ctx, &controlUID, &cancel); err == nil {
		t.Fatal("orphan VM without a journal was treated as an empty store")
	}
	if unlock, err := s.LaunchGuard(ctx, "ci-vm"); err == nil {
		unlock()
		t.Fatal("CI admitted while sandbox ownership was unknown")
	}
	// Simulate operator reconciliation, then verify the CI-only path recovers.
	if err := os.Remove(orphan); err != nil {
		t.Fatal(err)
	}
	if err := s.tick(ctx, ctx, &controlUID, &cancel); err != nil {
		t.Fatal(err)
	}
	unlock, err := s.LaunchGuard(ctx, "ci-vm")
	if err != nil {
		t.Fatal(err)
	}
	unlock()
}

// A warm VM still running after a restart takes a VM slot no journal
// charges, so CI must not launch before preparation has deleted it.
func TestLeftoverWarmVMKeepsCIClosed(t *testing.T) {
	capacity, node, _ := capacityFixture()
	s := &Service{Kube: capacity.Kube, Node: node.Name, Root: t.TempDir()}
	if err := os.MkdirAll(filepath.Join(s.Root, "tart", "vms", warmVMPrefix+"pod-uid"), 0700); err != nil {
		t.Fatal(err)
	}
	var controlUID string
	var cancel context.CancelFunc
	ctx := context.Background()
	_ = s.tick(ctx, ctx, &controlUID, &cancel)
	if unlock, err := s.LaunchGuard(ctx, "ci-vm"); err == nil {
		unlock()
		t.Fatal("CI admitted while an unclaimed warm VM may still run")
	}
}

// The fake API normally drops Pods immediately regardless of deletion grace.
// Leave graceful deletes in the tracker, as the real API does without a kubelet
// completing them, so lifecycle tests cannot hide leaked Terminating Pods.
func emulatePodDeletionGrace(k *fake.Clientset) {
	k.PrependReactor("delete", "pods", func(action ktesting.Action) (bool, runtime.Object, error) {
		opts := action.(ktesting.DeleteAction).GetDeleteOptions()
		if opts.GracePeriodSeconds == nil || *opts.GracePeriodSeconds != 0 {
			return true, nil, nil
		}
		return false, nil, nil
	})
}

func TestDeleteControlBeforeRuntimePrepared(t *testing.T) {
	now := metav1.Now()
	control := &corev1.Pod{ObjectMeta: metav1.ObjectMeta{
		Name: "control", Namespace: Namespace, UID: "control-1", DeletionTimestamp: &now,
		Labels: map[string]string{RoleLabel: "control"},
	}, Spec: corev1.PodSpec{NodeName: "mac-1", ServiceAccountName: ServiceAccount}}
	execution := control.DeepCopy()
	execution.Name, execution.UID = "execution", "execution-1"
	execution.Labels[RoleLabel] = "execution"
	execution.Finalizers = []string{ReservationFinalizer}
	foreign := control.DeepCopy()
	foreign.Name, foreign.UID, foreign.Spec.NodeName = "foreign", "foreign-1", "mac-2"
	k := fake.NewSimpleClientset(&corev1.Node{ObjectMeta: metav1.ObjectMeta{Name: "mac-1"}}, control, execution, foreign)
	emulatePodDeletionGrace(k)
	s := &Service{Kube: k, Node: "mac-1", Root: t.TempDir()}
	ctx, stop := context.WithCancel(context.Background())
	defer stop()
	cancel := context.CancelFunc(stop)
	controlUID := "control-1"
	if err := s.tick(context.Background(), context.Background(), &controlUID, &cancel); err != nil {
		t.Fatal(err)
	}
	if ctx.Err() == nil || cancel != nil || controlUID != "" {
		t.Fatal("deleted control connection remained active")
	}
	if _, err := k.CoreV1().Pods(Namespace).Get(context.Background(), control.Name, metav1.GetOptions{}); !apierrors.IsNotFound(err) {
		t.Fatalf("control Pod was not fully deleted: %v", err)
	}
	for _, name := range []string{execution.Name, foreign.Name} {
		if _, err := k.CoreV1().Pods(Namespace).Get(context.Background(), name, metav1.GetOptions{}); err != nil {
			t.Fatalf("deleted unfenced execution or foreign control %s: %v", name, err)
		}
	}
	for _, action := range k.Actions() {
		if deletion, ok := action.(ktesting.DeleteAction); ok {
			preconditions := deletion.GetDeleteOptions().Preconditions
			if preconditions == nil || preconditions.UID == nil || *preconditions.UID != types.UID("control-1") {
				t.Fatal("control deletion was not identity-fenced")
			}
		}
	}
}

func TestFencedReservationReleaseCompletesPodDeletion(t *testing.T) {
	k, _, r := capacityFixture()
	emulatePodDeletionGrace(k.Kube.(*fake.Clientset))
	ctx := context.Background()
	if err := k.Reserve(ctx, r); err != nil {
		t.Fatal(err)
	}
	if err := k.Release(ctx, r); err != nil {
		t.Fatal(err)
	}
	if _, err := k.Kube.CoreV1().Pods(Namespace).Get(ctx, reservationName(r.SandboxID, "mac-1"), metav1.GetOptions{}); !apierrors.IsNotFound(err) {
		t.Fatalf("fenced reservation remained Terminating: %v", err)
	}
}

func TestControlPreparationFailureDoesNotBlockIdleEviction(t *testing.T) {
	m, runtime, _, args := harness(t)
	m.Grace = time.Nanosecond
	capacity, node, _ := capacityFixture()
	m.Capacity = capacity
	ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
	defer cancel()
	if err := m.Create(ctx, args); err != nil {
		t.Fatal(err)
	}
	if err := m.Pause(ctx, args.SandboxID); err != nil {
		t.Fatal(err)
	}
	// A replacement control Pod cannot connect while the VM's idle grace is up.
	control := &corev1.Pod{ObjectMeta: metav1.ObjectMeta{
		Name: "control", Namespace: Namespace, UID: "replacement",
		Labels:      map[string]string{RoleLabel: "control"},
		Annotations: map[string]string{ConfigAnnotation: `{}`},
	}, Spec: corev1.PodSpec{NodeName: node.Name, ServiceAccountName: ServiceAccount}}
	if _, err := capacity.Kube.CoreV1().Pods(Namespace).Create(ctx, control, metav1.CreateOptions{}); err != nil {
		t.Fatal(err)
	}
	node.Annotations = nil
	if _, err := capacity.Kube.CoreV1().Nodes().Update(ctx, node, metav1.UpdateOptions{}); err != nil {
		t.Fatal(err)
	}
	runtime.saveStarted, runtime.saveRelease = make(chan struct{}), make(chan struct{})
	s := &Service{Kube: capacity.Kube, Node: node.Name, Root: t.TempDir(), manager: m, capacity: capacity, ready: true}
	done := make(chan error, 1)
	go func() { done <- s.Start(ctx) }()
	defer func() {
		cancel()
		if err := <-done; err != nil {
			t.Error(err)
		}
	}()
	select {
	case <-runtime.saveStarted:
	case <-ctx.Done():
		t.Fatal("invalid replacement control configuration blocked idle eviction")
	}
	// A checkpoint in progress must still retain its capacity reservation.
	if _, err := capacity.Kube.CoreV1().Pods(Namespace).Get(ctx, reservationName(args.SandboxID, "mac-1"), metav1.GetOptions{}); err != nil {
		t.Fatal(err)
	}
	close(runtime.saveRelease)
	for m.Snapshot()[0].Resident {
		select {
		case <-ctx.Done():
			t.Fatal("eviction did not finish")
		case <-time.After(10 * time.Millisecond):
		}
	}
	m.Gate.Lock()
	m.Gate.Unlock()
	if _, err := capacity.Kube.CoreV1().Pods(Namespace).Get(ctx, reservationName(args.SandboxID, "mac-1"), metav1.GetOptions{}); !apierrors.IsNotFound(err) {
		t.Fatalf("evicted sandbox retained capacity: %v", err)
	}
}

// Template preparation can wait an hour or more for an image pull or disk
// room. The control Pod must be Ready before that, or a chart rollout that
// waits on the DaemonSet times out while hosts prepare in the background.
func TestControlPodReadyBeforeTemplatePreparation(t *testing.T) {
	capacity, node, _ := capacityFixture()
	control := &corev1.Pod{ObjectMeta: metav1.ObjectMeta{
		Name: "control", Namespace: Namespace, UID: "control-1",
		Labels:      map[string]string{RoleLabel: "control"},
		Annotations: map[string]string{ConfigAnnotation: `{"url":"https://tuist.dev","image":"ghcr.io/tuist/tuist-runner@sha256:abc","template":"macos"}`},
	}, Spec: corev1.PodSpec{NodeName: node.Name, ServiceAccountName: ServiceAccount}}
	if _, err := capacity.Kube.CoreV1().Pods(Namespace).Create(context.Background(), control, metav1.CreateOptions{}); err != nil {
		t.Fatal(err)
	}
	s := &Service{Kube: capacity.Kube, Node: node.Name, Root: t.TempDir()}
	// A cancelled context stops the runtime build before it starts, so
	// preparation never finishes during this tick.
	ctx, cancel := context.WithCancel(context.Background())
	cancel()
	var controlUID string
	var stop context.CancelFunc
	if err := s.tick(ctx, ctx, &controlUID, &stop); err == nil {
		t.Fatal("preparation finished without building the runtime")
	}
	pod, err := capacity.Kube.CoreV1().Pods(Namespace).Get(context.Background(), control.Name, metav1.GetOptions{})
	if err != nil {
		t.Fatal(err)
	}
	if pod.Status.Phase != corev1.PodRunning || len(pod.Status.Conditions) != 1 || pod.Status.Conditions[0].Type != corev1.PodReady || pod.Status.Conditions[0].Status != corev1.ConditionTrue {
		t.Fatalf("control Pod not Ready while preparation is pending: %+v", pod.Status)
	}

	// After an API outage the node lifecycle controller marks the Pod NotReady
	// and leaves it Running. The next tick must make it Ready again.
	pod.Status.Conditions[0].Status = corev1.ConditionFalse
	if _, err = capacity.Kube.CoreV1().Pods(Namespace).UpdateStatus(context.Background(), pod, metav1.UpdateOptions{}); err != nil {
		t.Fatal(err)
	}
	_ = s.tick(ctx, ctx, &controlUID, &stop)
	pod, err = capacity.Kube.CoreV1().Pods(Namespace).Get(context.Background(), control.Name, metav1.GetOptions{})
	if err != nil {
		t.Fatal(err)
	}
	if pod.Status.Phase != corev1.PodRunning || len(pod.Status.Conditions) != 1 || pod.Status.Conditions[0].Status != corev1.ConditionTrue {
		t.Fatalf("control Pod stayed NotReady after the node recovered: %+v", pod.Status)
	}
}

func TestConfigServesTemplatesWithTheDefaultFirst(t *testing.T) {
	const def, other = "ghcr.io/tuist/tuist-runner@sha256:default", "ghcr.io/tuist/tuist-runner:xcode-27.0-abc"
	base := Config{URL: "https://tuist.dev", Image: def, Template: "macos"}
	for name, c := range map[string]struct {
		templates []TemplateConfig
		valid     bool
	}{
		"default alone":           {nil, true},
		"default then another":    {[]TemplateConfig{{"macos", def}, {"macos-xcode-27-0", other}}, true},
		"another first":           {[]TemplateConfig{{"macos-xcode-27-0", other}, {"macos", def}}, false},
		"duplicate name":          {[]TemplateConfig{{"macos", def}, {"macos", other}}, false},
		"unversioned other image": {[]TemplateConfig{{"macos", def}, {"macos-xcode-27-0", "ghcr.io/tuist/tuist-runner:latest"}}, false},
		"unnamed other template":  {[]TemplateConfig{{"macos", def}, {"", other}}, false},
		"Linux other template":    {[]TemplateConfig{{"macos", def}, {"linux-arm64", "ghcr.io/tuist/linux-sandbox@sha256:abc"}}, true},
	} {
		cfg := base
		cfg.Templates = c.templates
		if err := validateConfig(cfg); (err == nil) != c.valid {
			t.Errorf("%s: valid=%v, error=%v", name, c.valid, err)
		}
	}
	linux := Config{URL: "https://tuist.dev", Image: "ghcr.io/tuist/linux-sandbox@sha256:abc", Template: "linux-arm64"}
	if validateConfig(linux) == nil {
		t.Error("a Linux default template was accepted")
	}
}

// A host keeps its server connection while its control Pod is replaced,
// so a deploy does not cut the server off from its sandboxes while the new
// control's template is prepared (2026-12-02: up to six minutes).
func TestServerConnectionOutlivesItsControlUntilReplaced(t *testing.T) {
	s := &Service{}
	connect := func(uid string) *bool {
		closed := false
		s.closeConnection("control Pod " + uid + " connects")
		s.conn = serverConn{stop: func() { closed = true }, control: uid}
		return &closed
	}
	start := time.Now()
	old := connect("old")
	s.retireConnection(start, "control Pod changed")
	s.expireConnection(start.Add(10*time.Minute), true)
	if *old {
		t.Fatal("closed while a replacement control Pod was prepared")
	}
	replacement := connect("new")
	if !*old || *replacement {
		t.Fatal("the replacement's connection did not take over")
	}

	// A control Pod that is removed and not replaced closes it.
	s.retireConnection(start, "control Pod deleted")
	s.expireConnection(start.Add(retireWithoutControl-time.Second), false)
	if *replacement {
		t.Fatal("closed before the gap a DaemonSet roll needs")
	}
	s.expireConnection(start.Add(retireWithoutControl), false)
	if !*replacement || s.conn.stop != nil {
		t.Fatal("kept a connection no control Pod replaced")
	}

	// A replacement that never gets ready does not keep it forever.
	stuck := connect("stuck")
	s.retireConnection(start, "control Pod changed")
	s.expireConnection(start.Add(retireMax), true)
	if !*stuck {
		t.Fatal("kept a connection past retireMax")
	}
}

// A control Pod roll replaces the server connection while the old one runs
// a command, such as a guest exec or a log read: its result still reaches
// the server on the old connection, which closes only after it.
func TestControlHandoverAnswersTheOldConnectionsCommands(t *testing.T) {
	ctx, cancel := context.WithTimeout(context.Background(), 15*time.Second)
	defer cancel()
	capacity, node, _ := capacityFixture()
	k := capacity.Kube.(*fake.Clientset)
	k.PrependReactor("create", "serviceaccounts", func(action ktesting.Action) (bool, runtime.Object, error) {
		return true, &authenticationv1.TokenRequest{Status: authenticationv1.TokenRequestStatus{Token: "new-token"}}, nil
	})
	sessions := map[string]chan *websocket.Conn{"Bearer old-token": make(chan *websocket.Conn, 2), "Bearer new-token": make(chan *websocket.Conn, 2)}
	endpoint := httptest.NewTLSServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		accepted, ok := sessions[r.Header.Get("Authorization")]
		if !ok {
			http.Error(w, "unauthorized", http.StatusUnauthorized)
			return
		}
		if conn, err := websocket.Accept(w, r, nil); err == nil {
			accepted <- conn
		}
	}))
	defer endpoint.Close()
	previousClient := http.DefaultClient
	http.DefaultClient = endpoint.Client()
	defer func() { http.DefaultClient = previousClient }()
	session := func(token string) *websocket.Conn {
		t.Helper()
		select {
		case conn := <-sessions[token]:
			t.Cleanup(func() { conn.CloseNow() })
			if _, _, err := conn.Read(ctx); err != nil { // hello
				t.Fatal(err)
			}
			return conn
		case <-time.After(5 * time.Second):
			t.Fatalf("%s did not connect", token)
			return nil
		}
	}

	// The old control Pod's connection, running a command until released.
	release := make(chan struct{})
	old := server.New(server.Config{URL: endpoint.URL, NodeName: node.Name, HTTPClient: endpoint.Client(),
		Token:  func(context.Context) (string, error) { return "old-token", nil },
		Hello:  func() protocol.Hello { return protocol.Hello{Platform: "darwin", ControlUID: "old"} },
		Report: func() protocol.Report { return protocol.Report{Platform: "darwin", ControlUID: "old"} },
		Handler: func(context.Context, protocol.Command, func(protocol.Stream)) protocol.Result {
			<-release
			return protocol.Result{OK: true}
		}})
	oldCtx, stopOld := context.WithCancel(ctx)
	oldDone := make(chan struct{})
	go func() { defer close(oldDone); old.Run(oldCtx) }()
	oldServer := session("Bearer old-token")
	command, _ := json.Marshal(protocol.Command{Type: protocol.FrameCommand, ID: "c1", Op: "exec", Args: json.RawMessage(`{}`)})
	if err := oldServer.Write(ctx, websocket.MessageText, command); err != nil {
		t.Fatal(err)
	}

	cfg, _ := json.Marshal(Config{URL: endpoint.URL, Image: "ghcr.io/tuist/tuist-runner@sha256:current", Template: "macos"})
	control := &corev1.Pod{ObjectMeta: metav1.ObjectMeta{
		Name: "control", Namespace: Namespace, UID: "new",
		Labels: map[string]string{RoleLabel: "control"}, Annotations: map[string]string{ConfigAnnotation: string(cfg)},
	}, Spec: corev1.PodSpec{NodeName: node.Name, ServiceAccountName: ServiceAccount}}
	if _, err := k.CoreV1().Pods(Namespace).Create(ctx, control, metav1.CreateOptions{}); err != nil {
		t.Fatal(err)
	}
	m, _, _, _ := harness(t)
	m.Capacity = capacity
	m.Templates = NewTemplates(nil)
	s := &Service{Kube: k, Node: node.Name, Root: t.TempDir(), manager: m, capacity: capacity,
		conn: serverConn{stop: func() { stopOld(); <-oldDone }, idle: old.WaitIdle, control: "old"}}
	uid := "old"
	var stop context.CancelFunc
	defer func() {
		if stop != nil {
			stop()
		}
		s.closeConnection("test finished")
	}()
	if err := s.tick(ctx, ctx, &uid, &stop); err != nil {
		t.Fatal(err)
	}
	session("Bearer new-token")

	close(release)
	var result protocol.Result
	_, data, err := oldServer.Read(ctx)
	if err != nil {
		t.Fatalf("the old connection closed before answering its command: %v", err)
	}
	if err := json.Unmarshal(data, &result); err != nil || result.ID != "c1" || !result.OK {
		t.Fatalf("want the command's result on the old connection, got %s", data)
	}
	select {
	case <-oldDone:
	case <-time.After(5 * time.Second):
		t.Fatal("the old connection stayed open after answering its commands")
	}
}

func TestControlHandoverReconnectsDuringTemplatePreparation(t *testing.T) {
	const image = "ghcr.io/tuist/tuist-runner@sha256:next"
	const oldImage = "ghcr.io/tuist/tuist-runner@sha256:previous"
	for _, scenario := range []struct {
		name                     string
		cached, promoted, shared bool
	}{
		{name: "cold default"},
		{name: "cached previous default", cached: true},
		{name: "prepared versioned template becomes default", cached: true, promoted: true},
		// Only the default serves the previous default, never a template that
		// shares the new default image, such as a macOS release's bundle.
		{name: "template shares the new default image", cached: true, shared: true},
	} {
		t.Run(scenario.name, func(t *testing.T) {
			ctx, cancel := context.WithTimeout(context.Background(), 15*time.Second)
			defer cancel()
			capacity, node, _ := capacityFixture()
			k := capacity.Kube.(*fake.Clientset)
			k.PrependReactor("create", "serviceaccounts", func(action ktesting.Action) (bool, runtime.Object, error) {
				request := action.(ktesting.CreateAction).GetObject().(*authenticationv1.TokenRequest)
				if request.Spec.BoundObjectRef.UID != "replacement" {
					return true, nil, apierrors.NewForbidden(corev1.Resource("serviceaccounts"), ServiceAccount, fmt.Errorf("deleted control Pod"))
				}
				return true, &authenticationv1.TokenRequest{Status: authenticationv1.TokenRequestStatus{Token: "replacement-token"}}, nil
			})
			sessions := make(chan *websocket.Conn, 4)
			endpoint := httptest.NewTLSServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
				if r.Header.Get("Authorization") != "Bearer replacement-token" {
					http.Error(w, "unauthorized", http.StatusUnauthorized)
					return
				}
				conn, err := websocket.Accept(w, r, nil)
				if err == nil {
					sessions <- conn
				}
			}))
			defer endpoint.Close()
			previousClient := http.DefaultClient
			http.DefaultClient = endpoint.Client()
			defer func() { http.DefaultClient = previousClient }()
			config := Config{URL: endpoint.URL, Image: image, Template: "macos"}
			if scenario.promoted || scenario.shared {
				config.Templates = []TemplateConfig{{Template: "macos", Image: image}, {Template: "macos-xcode-27-1", Image: image}}
			}
			cfg, _ := json.Marshal(config)
			control := &corev1.Pod{ObjectMeta: metav1.ObjectMeta{
				Name: "control", Namespace: Namespace, UID: "replacement",
				Labels: map[string]string{RoleLabel: "control"}, Annotations: map[string]string{ConfigAnnotation: string(cfg)},
			}, Spec: corev1.PodSpec{NodeName: node.Name, ServiceAccountName: ServiceAccount}}
			if _, err := k.CoreV1().Pods(Namespace).Create(ctx, control, metav1.CreateOptions{}); err != nil {
				t.Fatal(err)
			}
			root := t.TempDir()
			binary := filepath.Join(root, "tart")
			// Hold image preparation until released, without blocking the real
			// Kubernetes identity minter, WebSocket transport or template reports.
			script := fmt.Sprintf(`#!/bin/sh
touch "$TART_HOME/preparing"
while [ ! -f "$TART_HOME/release" ]; do sleep 0.01; done
echo '[{"Name":%q,"Source":"OCI","Disk":80}]'
`, image)
			if err := os.WriteFile(binary, []byte(script), 0700); err != nil {
				t.Fatal(err)
			}
			m, _, _, _ := harness(t)
			m.Capacity = capacity
			m.Templates = NewTemplates(nil)
			if scenario.cached {
				m.Templates.set("macos", oldImage)
			}
			if scenario.promoted {
				m.Templates.set("macos-xcode-27-1", image)
			}
			m.Runtime = &TartRuntime{Client: &tart.Client{Binary: binary, HomeDir: root}, Templates: m.Templates}
			oldCtx, oldStop := context.WithCancel(ctx)
			s := &Service{Kube: k, Node: node.Name, Root: root, manager: m, capacity: capacity,
				conn: serverConn{stop: oldStop, control: "deleted"}}
			uid := "deleted"
			var stop context.CancelFunc = func() {}
			done := make(chan error, 1)
			go func() { done <- s.tick(ctx, ctx, &uid, &stop) }()
			defer func() {
				cancel()
				// Also release a failing baseline's synchronous preparation.
				_ = os.WriteFile(filepath.Join(root, "release"), nil, 0600)
				if err := <-done; err != nil && !t.Failed() {
					t.Error(err)
				}
				if stop != nil {
					stop()
				}
				s.closeConnection("test finished")
			}()
			connect := func() *websocket.Conn {
				t.Helper()
				select {
				case conn := <-sessions:
					t.Cleanup(func() { conn.CloseNow() })
					_, data, err := conn.Read(ctx)
					if err != nil {
						t.Fatal(err)
					}
					var hello protocol.Hello
					if err := json.Unmarshal(data, &hello); err != nil || hello.ControlUID != "replacement" || len(hello.Templates) != len(config.templates()) {
						t.Fatalf("bad replacement hello: %s (%v)", data, err)
					}
					wantTag := image
					if scenario.cached && !scenario.promoted {
						wantTag = oldImage
					}
					for i, got := range hello.Templates {
						ready, tag := scenario.cached, wantTag
						if scenario.shared && i > 0 {
							ready, tag = false, image
						}
						if got.Ready != ready || got.Tag != tag {
							t.Fatalf("wrong template advertised: %+v; want tag %s, ready %v", got, tag, ready)
						}
					}
					return conn
				case <-time.After(3 * time.Second):
					t.Fatal("replacement identity could not connect during image preparation")
					return nil
				}
			}
			conn := connect()
			select {
			case <-oldCtx.Done():
			case <-time.After(3 * time.Second):
				t.Fatal("replacement did not close the old control connection")
			}
			conn.CloseNow()
			conn = connect()
			if _, err := os.Stat(filepath.Join(root, "preparing")); err != nil {
				t.Fatalf("did not exercise pending image preparation: %v", err)
			}
			if err := os.WriteFile(filepath.Join(root, "release"), nil, 0600); err != nil {
				t.Fatal(err)
			}
			for {
				_, data, err := conn.Read(ctx)
				if err != nil {
					t.Fatal(err)
				}
				var report protocol.Report
				if err := json.Unmarshal(data, &report); err != nil {
					t.Fatal(err)
				}
				if len(report.Templates) == len(config.templates()) && report.Templates[0].Ready && report.Templates[0].Tag == image {
					break
				}
			}
		})
	}
}
