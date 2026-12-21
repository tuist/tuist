package telemetry

import (
	"context"
	"errors"
	"strings"
	"testing"
	"time"

	"github.com/go-logr/logr"
	"github.com/prometheus/client_golang/prometheus/testutil"
	metav1 "k8s.io/apimachinery/pkg/apis/meta/v1"
	"k8s.io/apimachinery/pkg/runtime"
	"sigs.k8s.io/controller-runtime/pkg/client"
	"sigs.k8s.io/controller-runtime/pkg/client/fake"

	"github.com/tuist/tuist/infra/rack-switch-controller/api/v1alpha1"
	"github.com/tuist/tuist/infra/rack-switch-controller/internal/omada"
	"github.com/tuist/tuist/infra/rack-switch-controller/internal/omada/omadatest"
	"github.com/tuist/tuist/infra/rack-switch-controller/internal/picos"
)

const (
	namespace = "omada"
	mgmtMAC   = "a8:29:48:fe:b4:be"
	torMAC    = "a8:29:48:fe:c0:01"
)

var now = time.Unix(1790000000, 0)

func rackSwitch(name, mac string, managedBy v1alpha1.ManagedBy) *v1alpha1.RackSwitch {
	return &v1alpha1.RackSwitch{
		ObjectMeta: metav1.ObjectMeta{Name: name, Namespace: namespace},
		Spec:       v1alpha1.RackSwitchSpec{Site: "ber1", MAC: mac, ManagedBy: managedBy},
	}
}

func newPoller(t *testing.T, fakeOmada *omadatest.Server, objects ...client.Object) (*Poller, client.Client) {
	t.Helper()
	scheme := runtime.NewScheme()
	if err := v1alpha1.AddToScheme(scheme); err != nil {
		t.Fatal(err)
	}
	k8s := fake.NewClientBuilder().WithScheme(scheme).WithObjects(objects...).Build()
	c := omada.New(fakeOmada.URL, func() (string, string, error) {
		return omadatest.ClientID, omadatest.ClientSecret, nil
	}, fakeOmada.RootCAs())
	p := New(c, omadatest.SiteName, k8s, namespace, logr.Discard())
	p.Now = func() time.Time { return now }
	return p, k8s
}

func expect(t *testing.T, p *Poller, exposition string, names ...string) {
	t.Helper()
	if err := testutil.CollectAndCompare(p, strings.NewReader(exposition), names...); err != nil {
		t.Fatal(err)
	}
}

const (
	helpUp          = "# HELP rack_switch_up 1 when the switch is reachable: the Omada controller reports it connected, or a PicOS switch answered the controller over SSH. 0 otherwise.\n# TYPE rack_switch_up gauge\n"
	helpCPU         = "# HELP rack_switch_cpu_utilization_ratio CPU utilization as the Omada controller last measured it.\n# TYPE rack_switch_cpu_utilization_ratio gauge\n"
	helpMemory      = "# HELP rack_switch_memory_utilization_ratio Memory utilization as the Omada controller last measured it.\n# TYPE rack_switch_memory_utilization_ratio gauge\n"
	helpTemperature = "# HELP rack_switch_temperature_celsius Chassis temperature from the Omada controller's health detail, averaged over the last ten minutes. Absent on a model without the sensor.\n# TYPE rack_switch_temperature_celsius gauge\n"
	helpOptic       = "# HELP rack_switch_optic_temperature_celsius Transceiver temperature from its digital diagnostics.\n# TYPE rack_switch_optic_temperature_celsius gauge\n"
	helpLast        = "# HELP rack_switch_telemetry_last_success_timestamp_seconds When the switches were last read from the Omada controller.\n# TYPE rack_switch_telemetry_last_success_timestamp_seconds gauge\n"
	helpErrors      = "# HELP rack_switch_telemetry_errors_total Failed reads while polling the switches, by what was being read.\n# TYPE rack_switch_telemetry_errors_total counter\n"
)

func TestPollExportsAConnectedSwitch(t *testing.T) {
	o := omadatest.New()
	defer o.Close()
	temperature := 41
	o.AddSwitch(omadatest.Switch{MAC: mgmtMAC, State: omadatest.Connected, CPU: 7, Memory: 63, Temperature: &temperature, Optics: []omada.Optic{{Port: 49, Temperature: ptr(38.5), DataReady: ptr(1)}}})
	p, _ := newPoller(t, o, rackSwitch("ber1-mgmt", mgmtMAC, v1alpha1.ManagedByController))

	p.poll(context.Background())

	expect(t, p, helpUp+`rack_switch_up{site="ber1",switch="ber1-mgmt"} 1
`+helpCPU+`rack_switch_cpu_utilization_ratio{site="ber1",switch="ber1-mgmt"} 0.07
`+helpMemory+`rack_switch_memory_utilization_ratio{site="ber1",switch="ber1-mgmt"} 0.63
`+helpTemperature+`rack_switch_temperature_celsius{site="ber1",switch="ber1-mgmt"} 41
`+helpOptic+`rack_switch_optic_temperature_celsius{port="49",site="ber1",switch="ber1-mgmt"} 38.5
`+helpLast+`rack_switch_telemetry_last_success_timestamp_seconds 1.79e+09
`,
		"rack_switch_up", "rack_switch_cpu_utilization_ratio", "rack_switch_memory_utilization_ratio",
		"rack_switch_temperature_celsius", "rack_switch_optic_temperature_celsius",
		"rack_switch_telemetry_last_success_timestamp_seconds")

	var healthQuery string
	for _, r := range o.Requests() {
		if strings.HasSuffix(r.Path, "/health/detail") {
			healthQuery = r.Query
		}
	}
	if want := "start=1789999400000&end=1790000000000"; healthQuery != want {
		t.Fatalf("health window = %q, want %q", healthQuery, want)
	}
}

func TestPollExportsOnlyOpticReadingsTheControllerMarksValid(t *testing.T) {
	o := omadatest.New()
	defer o.Close()
	o.AddSwitch(omadatest.Switch{MAC: mgmtMAC, State: omadatest.Connected, Optics: []omada.Optic{
		{Port: 49, Temperature: ptr(38.5), DataReady: ptr(1)},
		{Port: 50, Temperature: ptr(0.0), DataReady: ptr(0)},
		{Port: 51, Temperature: ptr(0.0)},
	}})
	p, _ := newPoller(t, o, rackSwitch("ber1-mgmt", mgmtMAC, v1alpha1.ManagedByController))

	p.poll(context.Background())

	expect(t, p, helpOptic+`rack_switch_optic_temperature_celsius{port="49",site="ber1",switch="ber1-mgmt"} 38.5
`, "rack_switch_optic_temperature_celsius")
}

func TestPollExportsOpticPowerInDbm(t *testing.T) {
	o := omadatest.New()
	defer o.Close()
	o.AddSwitch(omadatest.Switch{MAC: torMAC, State: omadatest.Connected, Optics: []omada.Optic{
		{Port: 29, Temperature: ptr(36.5), TxPowerDbm: ptr(-1.9), RxPowerDbm: ptr(-4.6), LossOfSignal: ptr(0), DataReady: ptr(1)},
		// A receiver without light: its dBm field is whatever the switch
		// computed from 0 mW, so loss of signal decides.
		{Port: 30, Temperature: ptr(37.0), TxPowerDbm: ptr(-2.2), RxPowerDbm: ptr(-40.0), LossOfSignal: ptr(1), DataReady: ptr(1)},
		{Port: 31, Temperature: ptr(0.0), TxPowerDbm: ptr(0.0), RxPowerDbm: ptr(0.0), DataReady: ptr(0)},
	}})
	p, _ := newPoller(t, o, rackSwitch("ber1-tor-b", torMAC, v1alpha1.ManagedByController))

	p.poll(context.Background())

	expect(t, p, `# HELP rack_switch_optic_tx_power_dbm Transceiver transmit power from its digital diagnostics.
# TYPE rack_switch_optic_tx_power_dbm gauge
rack_switch_optic_tx_power_dbm{port="29",site="ber1",switch="ber1-tor-b"} -1.9
rack_switch_optic_tx_power_dbm{port="30",site="ber1",switch="ber1-tor-b"} -2.2
# HELP rack_switch_optic_rx_power_dbm Transceiver receive power from its digital diagnostics; -Inf is no light.
# TYPE rack_switch_optic_rx_power_dbm gauge
rack_switch_optic_rx_power_dbm{port="29",site="ber1",switch="ber1-tor-b"} -4.6
rack_switch_optic_rx_power_dbm{port="30",site="ber1",switch="ber1-tor-b"} -Inf
`, "rack_switch_optic_tx_power_dbm", "rack_switch_optic_rx_power_dbm")
}

func ptr[T any](v T) *T { return &v }

func TestPollExportsNoTemperatureForAModelWithoutTheSensor(t *testing.T) {
	o := omadatest.New()
	defer o.Close()
	o.AddSwitch(omadatest.Switch{MAC: mgmtMAC, State: omadatest.Connected, CPU: 7, Memory: 63})
	p, _ := newPoller(t, o, rackSwitch("ber1-mgmt", mgmtMAC, v1alpha1.ManagedByController))

	p.poll(context.Background())

	expect(t, p, helpUp+`rack_switch_up{site="ber1",switch="ber1-mgmt"} 1
`, "rack_switch_up", "rack_switch_temperature_celsius")
}

func TestPollReportsADisconnectedSwitchAsDownAndNothingElse(t *testing.T) {
	o := omadatest.New()
	defer o.Close()
	o.AddSwitch(omadatest.Switch{MAC: mgmtMAC, State: omadatest.Disconnected, CPU: 7, Memory: 63})
	p, _ := newPoller(t, o, rackSwitch("ber1-mgmt", mgmtMAC, v1alpha1.ManagedByController))

	p.poll(context.Background())

	expect(t, p, helpUp+`rack_switch_up{site="ber1",switch="ber1-mgmt"} 0
`, "rack_switch_up", "rack_switch_cpu_utilization_ratio", "rack_switch_memory_utilization_ratio",
		"rack_switch_temperature_celsius", "rack_switch_optic_temperature_celsius")
	for _, r := range o.Requests() {
		if strings.Contains(r.Path, "/switches/") {
			t.Fatalf("read a disconnected switch: %s %s", r.Method, r.Path)
		}
	}
}

func TestPollExportsNothingForSwitchesTheControllerDoesNotManage(t *testing.T) {
	o := omadatest.New()
	defer o.Close()
	o.AddSwitch(omadatest.Switch{MAC: torMAC, State: omadatest.Connected, CPU: 3, Memory: 40})
	p, _ := newPoller(t, o,
		rackSwitch("ber1-tor-a", torMAC, v1alpha1.ManagedByStandalone),
		rackSwitch("ber1-tor-b", "", v1alpha1.ManagedByController),
		rackSwitch("ber1-mgmt", mgmtMAC, v1alpha1.ManagedByController),
	)

	p.poll(context.Background())

	expect(t, p, "", "rack_switch_up")
}

func TestPollForgetsASwitchThatIsRemoved(t *testing.T) {
	o := omadatest.New()
	defer o.Close()
	o.AddSwitch(omadatest.Switch{MAC: mgmtMAC, State: omadatest.Connected})
	o.AddSwitch(omadatest.Switch{MAC: torMAC, State: omadatest.Connected})
	tor := rackSwitch("ber1-tor-a", torMAC, v1alpha1.ManagedByController)
	p, k8s := newPoller(t, o, rackSwitch("ber1-mgmt", mgmtMAC, v1alpha1.ManagedByController), tor)
	p.poll(context.Background())

	if err := k8s.Delete(context.Background(), tor); err != nil {
		t.Fatal(err)
	}
	p.poll(context.Background())

	expect(t, p, helpUp+`rack_switch_up{site="ber1",switch="ber1-mgmt"} 1
`, "rack_switch_up")
}

func TestPollClearsReadingsWhenTheControllerCannotBeRead(t *testing.T) {
	o := omadatest.New()
	o.AddSwitch(omadatest.Switch{MAC: mgmtMAC, State: omadatest.Connected})
	p, _ := newPoller(t, o, rackSwitch("ber1-mgmt", mgmtMAC, v1alpha1.ManagedByController))
	p.poll(context.Background())
	o.Close()
	p.Now = func() time.Time { return now.Add(time.Minute) }

	p.poll(context.Background())

	expect(t, p, helpLast+`rack_switch_telemetry_last_success_timestamp_seconds 1.79e+09
`+helpErrors+`rack_switch_telemetry_errors_total{stage="site"} 1
`, "rack_switch_up", "rack_switch_telemetry_last_success_timestamp_seconds", "rack_switch_telemetry_errors_total")
}

func TestPollerIsLeaderOnly(t *testing.T) {
	var p Poller
	if !p.NeedLeaderElection() {
		t.Fatal("every replica would poll the controller")
	}
}

func TestRecordPicOSExportsPortsUntilTheReadingIsStale(t *testing.T) {
	p := New(nil, "", nil, namespace, logr.Discard())
	p.Now = func() time.Time { return now }
	p.PicOSMaxAge = 20 * time.Minute
	up, down := true, false
	p.RecordPicOS("larch", "larch-tor-b", true, []picos.Port{
		{Port: 2, Up: &down},
		{Port: 28, Up: &up, Temperature: ptr(32.0), TxPower: ptr(-1.28), RxPower: ptr(-4.18)},
	}, nil)
	// A switch reached whose ports could not be read is up, without ports.
	p.RecordPicOS("larch", "larch-tor-a", true, []picos.Port{{Port: 1, Up: &up}}, errors.New("no output"))
	p.RecordPicOS("larch", "larch-edge", false, nil, nil)

	names := []string{"rack_switch_up", "rack_switch_port_up", "rack_switch_optic_temperature_celsius",
		"rack_switch_optic_tx_power_dbm", "rack_switch_optic_rx_power_dbm", "rack_switch_telemetry_errors_total"}
	expect(t, p, helpUp+`rack_switch_up{site="larch",switch="larch-edge"} 0
rack_switch_up{site="larch",switch="larch-tor-a"} 1
rack_switch_up{site="larch",switch="larch-tor-b"} 1
# HELP rack_switch_port_up 1 when the port's link is up, 0 when it is down. PicOS switches only.
# TYPE rack_switch_port_up gauge
rack_switch_port_up{port="2",site="larch",switch="larch-tor-b"} 0
rack_switch_port_up{port="28",site="larch",switch="larch-tor-b"} 1
`+helpOptic+`rack_switch_optic_temperature_celsius{port="28",site="larch",switch="larch-tor-b"} 32
# HELP rack_switch_optic_tx_power_dbm Transceiver transmit power from its digital diagnostics.
# TYPE rack_switch_optic_tx_power_dbm gauge
rack_switch_optic_tx_power_dbm{port="28",site="larch",switch="larch-tor-b"} -1.28
# HELP rack_switch_optic_rx_power_dbm Transceiver receive power from its digital diagnostics; -Inf is no light.
# TYPE rack_switch_optic_rx_power_dbm gauge
rack_switch_optic_rx_power_dbm{port="28",site="larch",switch="larch-tor-b"} -4.18
`+helpErrors+`rack_switch_telemetry_errors_total{stage="picos-ports"} 1
`, names...)

	// The reconciler reads each switch once per resync; one it stopped
	// reading drops out rather than reporting its last ports as current.
	p.Now = func() time.Time { return now.Add(21 * time.Minute) }
	p.RecordPicOS("larch", "larch-edge", false, nil, nil)
	expect(t, p, helpUp+`rack_switch_up{site="larch",switch="larch-edge"} 0
`, "rack_switch_up", "rack_switch_optic_rx_power_dbm")

	p.ForgetPicOS("larch-edge")
	expect(t, p, "", "rack_switch_up")
}
