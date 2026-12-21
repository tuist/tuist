package omada

import (
	"context"
	"fmt"
	"math"
	"net/http"
	"time"
)

// HealthDimension is one dimension of a device's health detail. A model without
// the sensor reports Support false and no average.
type HealthDimension struct {
	Support bool `json:"support"`
	Average *int `json:"averageNum"`
}

// SwitchHealth is the part of a switch's health detail the telemetry reads.
type SwitchHealth struct {
	Temperature HealthDimension `json:"temperature"`
}

// SwitchHealth is the switch's health averaged over [start, end].
func (c *Client) SwitchHealth(ctx context.Context, siteID, mac string, start, end time.Time) (SwitchHealth, error) {
	var health SwitchHealth
	rest := fmt.Sprintf("/health/detail?start=%d&end=%d", start.UnixMilli(), end.UnixMilli())
	err := c.call(ctx, http.MethodGet, switchPath(siteID, mac, rest), nil, &health)
	return health, err
}

// Optic is the digital diagnostics of the transceiver in one port. The
// controller documents the temperature in Celsius, the powers in dBm (6.3 adds
// them beside the milliwatt ones), lossOfSignal as 1 when the receiver sees no
// light, and dataReady as 1 when the readings are valid and 0 when they are
// not.
type Optic struct {
	Port         int      `json:"port"`
	Temperature  *float64 `json:"temperature"`
	TxPowerDbm   *float64 `json:"txPowerDbm"`
	RxPowerDbm   *float64 `json:"rxPowerDbm"`
	LossOfSignal *int     `json:"lossOfSignal"`
	DataReady    *int     `json:"dataReady"`
}

// RxPower is the received power in dBm, -Inf when the receiver reports loss
// of signal (what rack_switch_optic_rx_power_dbm means by no light), and nil
// when the controller gave none.
func (o Optic) RxPower() *float64 {
	if o.LossOfSignal != nil && *o.LossOfSignal == 1 {
		v := math.Inf(-1)
		return &v
	}
	return o.RxPowerDbm
}

// Valid reports whether the controller marked the readings valid. An invalid
// entry still carries a temperature, typically 0, which is not a reading.
func (o Optic) Valid() bool {
	return o.DataReady != nil && *o.DataReady == 1 && o.Temperature != nil
}

// SwitchOptics lists the digital diagnostics of the switch's transceivers.
func (c *Client) SwitchOptics(ctx context.Context, siteID, mac string) ([]Optic, error) {
	var optics []Optic
	err := c.call(ctx, http.MethodGet, switchPath(siteID, mac, "/ddm/info"), nil, &optics)
	return optics, err
}
