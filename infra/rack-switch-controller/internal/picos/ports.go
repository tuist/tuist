package picos

import (
	"context"
	"fmt"
	"math"
	"regexp"
	"sort"
	"strconv"
	"strings"
)

// Port is one front-panel port's link state and, when a transceiver with
// digital diagnostics sits in it, that transceiver's readings. A reading the
// switch did not print as a number is nil.
type Port struct {
	Port int
	// Up is the link state, nil when the interface table did not list the
	// port.
	Up          *bool
	Temperature *float64
	TxPower     *float64
	RxPower     *float64
}

// portCommands are the two tables the ports are read from: one row per
// interface with its link status, and one row per transceiver with its
// diagnostics.
var portCommands = []string{"show interface brief", "show interface diagnostics optics all"}

// Ports reads every port's link state and transceiver diagnostics, as one
// session on the CLI connection the client keeps.
func (c *Client) Ports(ctx context.Context) ([]Port, error) {
	out, err := c.RunCLI(ctx, portCommands)
	if err != nil {
		return nil, err
	}
	return ParsePorts(out)
}

// Ports reads the ports of the switch at address; see Client.Ports.
func (e *Engine) Ports(ctx context.Context, address, pin string) ([]Port, error) {
	return e.client(address, pin).Ports(ctx)
}

// interfacePattern is a front-panel port, such as te-1/1/28, which PicOS 4.4
// prints with its panel label after it, as in te-1/1/1(49). The number the
// spec uses is the last part of the name, as PortName renders it.
var interfacePattern = regexp.MustCompile(`^[a-z]+-\d+/\d+/(\d+)(?:\(\d+\))?$`)

// tagPattern is what PicOS 4.7 prints after a reading: the transceiver channel
// it is for, " [C1]", and on some platforms its alarm state, "(OK)".
var tagPattern = regexp.MustCompile(`\(\w+\)|\[C\d+\]`)

// ParsePorts reads what Ports' commands printed. Each command's output follows
// the "Execute command:" line pica_sh echoes for it. An output it cannot find,
// or an interface table without one port in it, is an error rather than no
// ports, so a change in PicOS's format shows as a failed read.
func ParsePorts(text string) ([]Port, error) {
	ports := map[int]*Port{}
	port := func(n int) *Port {
		if ports[n] == nil {
			ports[n] = &Port{Port: n}
		}
		return ports[n]
	}
	var sawBrief, sawOptics bool
	for _, block := range strings.Split(text, "Execute command: ")[1:] {
		switch {
		case strings.HasPrefix(block, portCommands[0]):
			sawBrief = true
			// Interface  Management  Status  Flow Control  Duplex  Speed  Description
			for _, line := range strings.Split(block, "\n") {
				f := strings.Fields(line)
				if len(f) < 3 {
					continue
				}
				n, ok := portNumber(f[0])
				if !ok || (f[2] != "Up" && f[2] != "Down") {
					continue
				}
				up := f[2] == "Up"
				port(n).Up = &up
			}
		case strings.HasPrefix(block, portCommands[1]):
			sawOptics = true
			// Interface  Temp(C/F)  Voltage(V)  Bias(mA)  Tx Power(dBm)  Rx Power(dBm)  Module Type
			// A multi-channel module continues on lines without an interface,
			// one per further channel; only the first channel is read. A module type
			// with a space in it adds fields after the readings.
			for _, line := range strings.Split(block, "\n") {
				f := strings.Fields(tagPattern.ReplaceAllString(line, " "))
				if len(f) < 7 {
					continue
				}
				n, ok := portNumber(f[0])
				if !ok {
					continue
				}
				p := port(n)
				p.Temperature = number(strings.SplitN(f[1], "/", 2)[0])
				p.TxPower = number(f[4])
				p.RxPower = number(f[5])
			}
		}
	}
	if !sawBrief || !sawOptics {
		return nil, fmt.Errorf("the switch printed no output for %q", strings.Join(portCommands, "; "))
	}
	var result []Port
	for _, p := range ports {
		result = append(result, *p)
	}
	sort.Slice(result, func(i, j int) bool { return result[i].Port < result[j].Port })
	if !anyLink(result) {
		return nil, fmt.Errorf("no port's link state in the output of %q", portCommands[0])
	}
	return result, nil
}

func anyLink(ports []Port) bool {
	for _, p := range ports {
		if p.Up != nil {
			return true
		}
	}
	return false
}

func portNumber(name string) (int, bool) {
	m := interfacePattern.FindStringSubmatch(name)
	if m == nil {
		return 0, false
	}
	n, err := strconv.Atoi(m[1])
	return n, err == nil
}

// number is a reading, or nil for one the switch printed as something else,
// such as N/A.
func number(s string) *float64 {
	v, err := strconv.ParseFloat(s, 64)
	if err != nil || math.IsNaN(v) {
		return nil
	}
	return &v
}
