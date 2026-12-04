package cloudflare

import (
	"context"
	"fmt"
	"net/http"
)

// CustomCertificate is one zone custom certificate
// (/zones/{zoneId}/custom_certificates). Only the fields the operator
// reads are modeled. Signature names the algorithm the issuer signed
// with (for example ECDSAWithSHA384 or SHA256WithRSA); Cloudflare groups
// an ECDSA and an RSA certificate with the same hosts into one pack.
type CustomCertificate struct {
	ID           string   `json:"id"`
	Hosts        []string `json:"hosts"`
	Issuer       string   `json:"issuer,omitempty"`
	Signature    string   `json:"signature,omitempty"`
	Status       string   `json:"status,omitempty"`
	BundleMethod string   `json:"bundle_method,omitempty"`
	ExpiresOn    string   `json:"expires_on,omitempty"`
	Priority     float64  `json:"priority,omitempty"`
}

// CustomCertificateUpload is the body of a create or replace. Type is
// sent only on create; Cloudflare rejects changing it afterwards.
type CustomCertificateUpload struct {
	Certificate  string `json:"certificate"`
	PrivateKey   string `json:"private_key"`
	BundleMethod string `json:"bundle_method,omitempty"`
	Type         string `json:"type,omitempty"`
}

// ListCustomCertificates returns the zone's custom certificates. A zone
// holds a handful at most, so one page of 50 is enough; more than that
// is reported rather than silently truncated.
func (c *Client) ListCustomCertificates(ctx context.Context, zoneID string) ([]CustomCertificate, error) {
	path := fmt.Sprintf("/zones/%s/custom_certificates?per_page=50", zoneID)
	var wrapper struct {
		Result     []CustomCertificate `json:"result"`
		ResultInfo struct {
			TotalCount int `json:"total_count"`
		} `json:"result_info"`
	}
	if _, err := c.do(ctx, http.MethodGet, path, nil, &wrapper); err != nil {
		return nil, err
	}
	if wrapper.ResultInfo.TotalCount > len(wrapper.Result) {
		return nil, fmt.Errorf("zone has %d custom certificates, more than one page", wrapper.ResultInfo.TotalCount)
	}
	return wrapper.Result, nil
}

// GetCustomCertificate returns one custom certificate, or (nil, nil)
// when it no longer exists.
func (c *Client) GetCustomCertificate(ctx context.Context, zoneID, id string) (*CustomCertificate, error) {
	path := fmt.Sprintf("/zones/%s/custom_certificates/%s", zoneID, id)
	var wrapper struct {
		Result CustomCertificate `json:"result"`
	}
	if _, err := c.do(ctx, http.MethodGet, path, nil, &wrapper); err != nil {
		if IsNotFound(err) {
			return nil, nil
		}
		return nil, err
	}
	return &wrapper.Result, nil
}

// CreateCustomCertificate uploads a new custom certificate.
func (c *Client) CreateCustomCertificate(ctx context.Context, zoneID string, body CustomCertificateUpload) (*CustomCertificate, error) {
	path := fmt.Sprintf("/zones/%s/custom_certificates", zoneID)
	var wrapper struct {
		Result CustomCertificate `json:"result"`
	}
	if _, err := c.do(ctx, http.MethodPost, path, body, &wrapper); err != nil {
		return nil, err
	}
	return &wrapper.Result, nil
}

// ReplaceCustomCertificate re-uploads the certificate and key of an
// existing custom certificate, keeping its id and pack.
func (c *Client) ReplaceCustomCertificate(ctx context.Context, zoneID, id string, body CustomCertificateUpload) (*CustomCertificate, error) {
	path := fmt.Sprintf("/zones/%s/custom_certificates/%s", zoneID, id)
	body.Type = ""
	var wrapper struct {
		Result CustomCertificate `json:"result"`
	}
	if _, err := c.do(ctx, http.MethodPatch, path, body, &wrapper); err != nil {
		return nil, err
	}
	return &wrapper.Result, nil
}

// DeleteCustomCertificate removes a custom certificate. A missing one
// counts as deleted.
func (c *Client) DeleteCustomCertificate(ctx context.Context, zoneID, id string) error {
	path := fmt.Sprintf("/zones/%s/custom_certificates/%s", zoneID, id)
	if _, err := c.do(ctx, http.MethodDelete, path, nil, nil); err != nil {
		if IsNotFound(err) {
			return nil
		}
		return err
	}
	return nil
}
