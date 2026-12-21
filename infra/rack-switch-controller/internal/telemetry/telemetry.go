// Package telemetry exports the health of the rack's switches on the manager's
// metrics endpoint: Omada switches as the Omada controller reports them, PicOS
// switches as the reconciler last read them.
//
// It reads the controller rather than the switches. A switch allows only a
// handful of SSH logins per boot (infra/rack-switch-fleet/AGENTS.md), so
// polling it directly would lock out the operators, and SNMP is off on every
// switch in the site. The controller already talks to each adopted switch, so
// its API is the one read path that costs the switches nothing. A PicOS switch
// has no such controller, so the reconciler reads its ports over the CLI
// connection it already keeps for the switch (internal/picos) and records
// them here.
package telemetry

import (
	"context"
	"strconv"
	"sync"
	"time"

	"github.com/go-logr/logr"
	"github.com/prometheus/client_golang/prometheus"
	"sigs.k8s.io/controller-runtime/pkg/client"

	"github.com/tuist/tuist/infra/rack-switch-controller/api/v1alpha1"
	"github.com/tuist/tuist/infra/rack-switch-controller/internal/omada"
	"github.com/tuist/tuist/infra/rack-switch-controller/internal/picos"
)

const (
	// The controller samples its devices on its own schedule, so reading it
	// more often only returns the same numbers.
	pollInterval = time.Minute
	pollTimeout  = 30 * time.Second
	// The span the health detail averages the chassis temperature over.
	healthWindow = 10 * time.Minute
)

var (
	upDesc = prometheus.NewDesc("rack_switch_up",
		"1 when the switch is reachable: the Omada controller reports it connected, or a PicOS switch answered the controller over SSH. 0 otherwise.",
		[]string{"site", "switch"}, nil)
	cpuDesc = prometheus.NewDesc("rack_switch_cpu_utilization_ratio",
		"CPU utilization as the Omada controller last measured it.",
		[]string{"site", "switch"}, nil)
	memoryDesc = prometheus.NewDesc("rack_switch_memory_utilization_ratio",
		"Memory utilization as the Omada controller last measured it.",
		[]string{"site", "switch"}, nil)
	temperatureDesc = prometheus.NewDesc("rack_switch_temperature_celsius",
		"Chassis temperature from the Omada controller's health detail, averaged over the last ten minutes. Absent on a model without the sensor.",
		[]string{"site", "switch"}, nil)
	opticDesc = prometheus.NewDesc("rack_switch_optic_temperature_celsius",
		"Transceiver temperature from its digital diagnostics.",
		[]string{"site", "switch", "port"}, nil)
	portUpDesc = prometheus.NewDesc("rack_switch_port_up",
		"1 when the port's link is up, 0 when it is down. PicOS switches only.",
		[]string{"site", "switch", "port"}, nil)
	opticTxDesc = prometheus.NewDesc("rack_switch_optic_tx_power_dbm",
		"Transceiver transmit power from its digital diagnostics.",
		[]string{"site", "switch", "port"}, nil)
	opticRxDesc = prometheus.NewDesc("rack_switch_optic_rx_power_dbm",
		"Transceiver receive power from its digital diagnostics; -Inf is no light.",
		[]string{"site", "switch", "port"}, nil)
	lastSuccessDesc = prometheus.NewDesc("rack_switch_telemetry_last_success_timestamp_seconds",
		"When the switches were last read from the Omada controller.",
		nil, nil)
)

type reading struct {
	site        string
	name        string
	up          bool
	cpu         *int
	memory      *int
	temperature *int
	optics      []omada.Optic
}

// picosReading is what the reconciler last read from a PicOS switch.
type picosReading struct {
	site, name string
	up         bool
	ports      []picos.Port
	at         time.Time
}

// Poller reads every switch the controller manages from the Omada controller
// once a minute, and exports what the reconciler records of PicOS switches.
// Both happen on the leader only, so the controller is read once however many
// replicas there are, and a replica that is not leading exports nothing.
// Without an Omada controller it is registered for the PicOS readings alone
// and never started.
type Poller struct {
	Omada     *omada.Client
	Site      string
	Reader    client.Reader
	Namespace string
	Log       logr.Logger
	Now       func() time.Time
	// PicOSMaxAge is how long a PicOS reading is exported after it was taken;
	// zero exports it until the next. The reconciler reads each switch once
	// per resync, so an older reading means it stopped reading the switch.
	PicOSMaxAge time.Duration

	errors *prometheus.CounterVec

	mu          sync.Mutex
	readings    []reading
	lastSuccess time.Time
	picos       map[string]picosReading
}

// New returns a Poller for the switches in namespace, adopted into site.
func New(o *omada.Client, site string, reader client.Reader, namespace string, log logr.Logger) *Poller {
	return &Poller{
		Omada:     o,
		Site:      site,
		Reader:    reader,
		Namespace: namespace,
		Log:       log,
		Now:       time.Now,
		errors: prometheus.NewCounterVec(prometheus.CounterOpts{
			Name: "rack_switch_telemetry_errors_total",
			Help: "Failed reads while polling the switches, by what was being read.",
		}, []string{"stage"}),
	}
}

// NeedLeaderElection keeps the poller on the leader.
func (p *Poller) NeedLeaderElection() bool { return true }

// Start polls until ctx is done.
func (p *Poller) Start(ctx context.Context) error {
	ticker := time.NewTicker(pollInterval)
	defer ticker.Stop()
	for {
		p.poll(ctx)
		select {
		case <-ctx.Done():
			return nil
		case <-ticker.C:
		}
	}
}

func (p *Poller) poll(ctx context.Context) {
	ctx, cancel := context.WithTimeout(ctx, pollTimeout)
	defer cancel()

	var switches v1alpha1.RackSwitchList
	if err := p.Reader.List(ctx, &switches, client.InNamespace(p.Namespace)); err != nil {
		p.fail("switches", err)
		return
	}
	siteID, err := p.Omada.SiteID(ctx, p.Site)
	if err != nil {
		p.fail("site", err)
		return
	}
	devices, err := p.Omada.Devices(ctx, siteID)
	if err != nil {
		p.fail("devices", err)
		return
	}
	byMAC := make(map[string]omada.Device, len(devices))
	for _, d := range devices {
		byMAC[d.MAC] = d
	}

	now := p.Now()
	var readings []reading
	for _, sw := range switches.Items {
		// A standalone switch is changed over SSH and is not adopted, so the
		// controller has nothing to report for it.
		// A PicOS switch's reading comes from the reconciler (RecordPicOS).
		if sw.Spec.ManagedBy != v1alpha1.ManagedByController || sw.Spec.MAC == "" || sw.Spec.Driver == v1alpha1.DriverPicOS {
			continue
		}
		device, ok := byMAC[omada.ControllerMAC(sw.Spec.MAC)]
		if !ok {
			continue
		}
		r := reading{site: sw.Spec.Site, name: sw.Name, up: device.Status == omada.StatusConnected}
		// The controller keeps the last numbers of a switch it has lost, and
		// those are not current.
		if r.up {
			r.cpu, r.memory = device.CPUUtil, device.MemUtil
			health, err := p.Omada.SwitchHealth(ctx, siteID, sw.Spec.MAC, now.Add(-healthWindow), now)
			switch {
			case err != nil:
				p.count("health", sw.Name, err)
			case health.Temperature.Support:
				r.temperature = health.Temperature.Average
			}
			optics, err := p.Omada.SwitchOptics(ctx, siteID, sw.Spec.MAC)
			if err != nil {
				p.count("optics", sw.Name, err)
			} else {
				r.optics = optics
			}
		}
		readings = append(readings, r)
	}

	p.mu.Lock()
	p.readings = readings
	p.lastSuccess = now
	p.mu.Unlock()
}

// RecordPicOS keeps what the reconciler read of the PicOS switch name: whether
// it reached the switch, and its ports. A failed port read, err, is counted,
// and the switch is exported without ports.
func (p *Poller) RecordPicOS(site, name string, up bool, ports []picos.Port, err error) {
	if err != nil {
		p.count("picos-ports", name, err)
		ports = nil
	}
	p.mu.Lock()
	defer p.mu.Unlock()
	if p.picos == nil {
		p.picos = map[string]picosReading{}
	}
	p.picos[name] = picosReading{site: site, name: name, up: up, ports: ports, at: p.Now()}
}

// ForgetPicOS stops exporting the switch name, as after it is deleted.
func (p *Poller) ForgetPicOS(name string) {
	p.mu.Lock()
	defer p.mu.Unlock()
	delete(p.picos, name)
}

// fail drops every reading, since the last ones can no longer be told apart
// from current ones, and leaves the last success where it was.
func (p *Poller) fail(stage string, err error) {
	p.errors.WithLabelValues(stage).Inc()
	p.Log.Error(err, "read switch telemetry", "stage", stage)
	p.mu.Lock()
	p.readings = nil
	p.mu.Unlock()
}

func (p *Poller) count(stage, name string, err error) {
	p.errors.WithLabelValues(stage).Inc()
	p.Log.Error(err, "read switch telemetry", "stage", stage, "switch", name)
}

// Describe implements prometheus.Collector.
func (p *Poller) Describe(ch chan<- *prometheus.Desc) {
	for _, d := range []*prometheus.Desc{upDesc, cpuDesc, memoryDesc, temperatureDesc, opticDesc, portUpDesc, opticTxDesc, opticRxDesc, lastSuccessDesc} {
		ch <- d
	}
	p.errors.Describe(ch)
}

// Collect implements prometheus.Collector.
func (p *Poller) Collect(ch chan<- prometheus.Metric) {
	p.mu.Lock()
	readings, lastSuccess := p.readings, p.lastSuccess
	var picosReadings []picosReading
	for _, r := range p.picos {
		if p.PicOSMaxAge == 0 || p.Now().Sub(r.at) <= p.PicOSMaxAge {
			picosReadings = append(picosReadings, r)
		}
	}
	p.mu.Unlock()

	for _, r := range picosReadings {
		ch <- prometheus.MustNewConstMetric(upDesc, prometheus.GaugeValue, gauge(r.up), r.site, r.name)
		for _, port := range r.ports {
			labels := []string{r.site, r.name, strconv.Itoa(port.Port)}
			if port.Up != nil {
				ch <- prometheus.MustNewConstMetric(portUpDesc, prometheus.GaugeValue, gauge(*port.Up), labels...)
			}
			for desc, v := range map[*prometheus.Desc]*float64{opticDesc: port.Temperature, opticTxDesc: port.TxPower, opticRxDesc: port.RxPower} {
				if v != nil {
					ch <- prometheus.MustNewConstMetric(desc, prometheus.GaugeValue, *v, labels...)
				}
			}
		}
	}
	for _, r := range readings {
		ch <- prometheus.MustNewConstMetric(upDesc, prometheus.GaugeValue, gauge(r.up), r.site, r.name)
		if r.cpu != nil {
			ch <- prometheus.MustNewConstMetric(cpuDesc, prometheus.GaugeValue, float64(*r.cpu)/100, r.site, r.name)
		}
		if r.memory != nil {
			ch <- prometheus.MustNewConstMetric(memoryDesc, prometheus.GaugeValue, float64(*r.memory)/100, r.site, r.name)
		}
		if r.temperature != nil {
			ch <- prometheus.MustNewConstMetric(temperatureDesc, prometheus.GaugeValue, float64(*r.temperature), r.site, r.name)
		}
		for _, o := range r.optics {
			if !o.Valid() {
				continue
			}
			port := strconv.Itoa(o.Port)
			ch <- prometheus.MustNewConstMetric(opticDesc, prometheus.GaugeValue, *o.Temperature, r.site, r.name, port)
			for desc, v := range map[*prometheus.Desc]*float64{opticTxDesc: o.TxPowerDbm, opticRxDesc: o.RxPower()} {
				if v != nil {
					ch <- prometheus.MustNewConstMetric(desc, prometheus.GaugeValue, *v, r.site, r.name, port)
				}
			}
		}
	}
	if !lastSuccess.IsZero() {
		ch <- prometheus.MustNewConstMetric(lastSuccessDesc, prometheus.GaugeValue, float64(lastSuccess.UnixNano())/1e9)
	}
	p.errors.Collect(ch)
}

func gauge(b bool) float64 {
	if b {
		return 1
	}
	return 0
}
