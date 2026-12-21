package picos

import (
	"math"
	"strings"
	"testing"
)

// larchOptics is what larch-tor-b printed for te-1/1/28 on 18 Dec 2026 (PicOS
// 4.7.1M-EC1), echo line included.
const larchOptics = `Execute command: show interface diagnostics optics all
.
Interface      Temp(C/F)               Voltage(V)    Bias(mA)            Tx Power(dBm)         Rx Power(dBm)         Module Type
-------------  ----------------------  ------------  ------------------  --------------------  --------------------  ----------------
te-1/1/28      32.00/89.60             3.28          38.51 [C1]          -1.28 [C1]            -4.18 [C1]            10G_BASE_LR

tuist@larch-tor-b> 
`

// brief is the interface table as the PicOS 4.4 and 4.5 references print it.
const brief = `Execute command: show interface brief.
Interface      Management Status Flow Control Duplex Speed   Description
-------------- ---------- ------ ------------ ------ ------- ------------------------------
te-1/1/1       Enabled    Up     Disabled     Full   10Gb/s  larch-mini-01
te-1/1/2       Disabled   Down   Disabled     Full   Auto
te-1/1/28      Enabled    Up     Disabled     Full   10Gb/s  inter-site alder
ae1            Enabled    Up     Disabled     Full   20Gb/s  edge-a

tuist@larch-tor-b> 
`

func TestParsePortsReadsLinkAndOptics(t *testing.T) {
	ports, err := ParsePorts("Welcome to PICOS\ntuist@larch-tor-b> \n" + brief + larchOptics)
	if err != nil {
		t.Fatal(err)
	}
	got := map[int]Port{}
	for _, p := range ports {
		got[p.Port] = p
	}
	if len(ports) != 3 {
		t.Fatalf("ports = %+v, want 1, 2 and 28 (not ae1)", ports)
	}
	// Management Disabled with Status Down tells the admin state from the link.
	if !*got[1].Up || *got[2].Up || !*got[28].Up {
		t.Fatalf("link states = %v %v %v, want up, down, up", *got[1].Up, *got[2].Up, *got[28].Up)
	}
	if got[1].RxPower != nil || got[1].Temperature != nil {
		t.Fatalf("port 1 has no transceiver row but got %+v", got[1])
	}
	p := got[28]
	// The temperature is the Celsius half, and the channel tags are not
	// columns: Tx and Rx are the fifth and sixth readings, not the bias.
	if *p.Temperature != 32 || *p.TxPower != -1.28 || *p.RxPower != -4.18 {
		t.Fatalf("te-1/1/28 = temp %v tx %v rx %v, want 32, -1.28, -4.18", *p.Temperature, *p.TxPower, *p.RxPower)
	}
}

func TestParsePortsReadsTheDocumentedVariants(t *testing.T) {
	// PicOS 4.4 adds the panel label to the name and has no channel tags;
	// 4.7 on other platforms adds an alarm state to each reading and a line
	// per further channel, which carries no interface. N/A is no reading,
	// and -inf is a receiver with no light, which is a reading.
	optics := `Execute command: show interface diagnostics optics all.
Interface      Temp(C/F)    Voltage(V) Bias(mA) Tx Power(dBm) Rx Power(dBm) Module Type
-------------- ------------ ---------- -------- ------------- ------------- -----------
te-1/1/1(49)   27.78/82.00  3.27       6.88     -3.38         -20.00        10G_BASE_SR
te-1/1/2       41.00/105.80(OK) 3.28(OK) 0.00(ALARM) [C1] -20.00(ALARM) [C1] 0.84(OK) [C1] 400G_BASE_FR4
                            59.87(OK) [C2] 2.73(OK) [C2] 0.59(OK) [C2]
te-1/1/3       N/A          N/A        N/A      N/A           -inf          10G_BASE_LR
`
	ports, err := ParsePorts(brief + optics)
	if err != nil {
		t.Fatal(err)
	}
	got := map[int]Port{}
	for _, p := range ports {
		got[p.Port] = p
	}
	if p := got[1]; p.RxPower == nil || *p.RxPower != -20 || *p.Temperature != 27.78 {
		t.Fatalf("te-1/1/1(49) = %+v, want it read as port 1 with rx -20", p)
	}
	if p := got[2]; p.TxPower == nil || *p.TxPower != -20 || *p.RxPower != 0.84 || *p.Temperature != 41 {
		t.Fatalf("te-1/1/2 = %+v, want channel 1: temp 41, tx -20, rx 0.84", p)
	}
	if p := got[3]; p.Temperature != nil || p.TxPower != nil || p.RxPower == nil || !math.IsInf(*p.RxPower, -1) {
		t.Fatalf("te-1/1/3 = %+v, want no temperature or tx and rx -inf", p)
	}
}

func TestParsePortsRefusesOutputItCannotRead(t *testing.T) {
	for name, text := range map[string]string{
		"no optics output":        brief,
		"no interface table":      larchOptics,
		"interface table changed": strings.ReplaceAll(brief, "Up ", "up "),
	} {
		if _, err := ParsePorts(strings.ReplaceAll(text, "Down", "down")); err == nil {
			t.Errorf("%s: no error", name)
		}
	}
}
