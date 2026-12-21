package imagebuild

import (
	"context"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"fmt"
	"io"
	"net"
	"net/http"
	"net/netip"
	"net/url"
	"os"
	"path/filepath"
	"regexp"
	"strings"
	"time"
)

var publicSource = regexp.MustCompile(`^(docker\.io|ghcr\.io)/([a-z0-9]+(?:(?:[._]|__|-+)[a-z0-9]+)*(?:/[a-z0-9]+(?:(?:[._]|__|-+)[a-z0-9]+)*)+)@(sha256:[a-f0-9]{64})$`)

// PublicHTTPClient never uses ambient proxy credentials or dials a non-public
// address, including after a registry redirects a blob to object storage. DNS
// is resolved once per dial and the checked address is the address dialled.
func PublicHTTPClient() *http.Client {
	transport := &http.Transport{
		TLSHandshakeTimeout:   15 * time.Second,
		ResponseHeaderTimeout: 30 * time.Second,
		DisableCompression:    true,
		DialContext: func(ctx context.Context, network, address string) (net.Conn, error) {
			host, port, err := net.SplitHostPort(address)
			if err != nil || port != "443" {
				return nil, fmt.Errorf("only public HTTPS endpoints are allowed")
			}
			ips, err := net.DefaultResolver.LookupNetIP(ctx, "ip", host)
			if err != nil {
				return nil, fmt.Errorf("endpoint DNS lookup failed")
			}
			for _, ip := range ips {
				if !publicIP(ip) {
					return nil, fmt.Errorf("endpoint resolved to a non-public address")
				}
			}
			for _, ip := range ips {
				conn, err := (&net.Dialer{Timeout: 15 * time.Second}).DialContext(ctx, network, net.JoinHostPort(ip.String(), port))
				if err == nil {
					return conn, nil
				}
			}
			return nil, fmt.Errorf("endpoint connection failed")
		},
	}
	return &http.Client{Transport: transport, CheckRedirect: func(req *http.Request, via []*http.Request) error {
		if len(via) >= 5 || req.URL.Scheme != "https" || req.URL.User != nil || (req.URL.Port() != "" && req.URL.Port() != "443") {
			return fmt.Errorf("redirect refused")
		}
		if req.URL.Host != via[0].URL.Host {
			req.Header.Del("Authorization")
		}
		return nil
	}}
}

func publicIP(ip netip.Addr) bool {
	ip = ip.Unmap()
	if !ip.IsGlobalUnicast() || ip.IsPrivate() || ip.IsLoopback() || ip.IsLinkLocalUnicast() {
		return false
	}
	// GlobalUnicast includes reserved/documentation/CGNAT and IPv6 transition
	// ranges. None may become a route to metadata or cluster-local services.
	for _, cidr := range []string{"0.0.0.0/8", "100.64.0.0/10", "192.0.0.0/24", "192.0.2.0/24", "198.18.0.0/15", "198.51.100.0/24", "203.0.113.0/24", "240.0.0.0/4", "2001::/23", "2002::/16", "64:ff9b::/96", "64:ff9b:1::/48"} {
		if netip.MustParsePrefix(cidr).Contains(ip) {
			return false
		}
	}
	return ip.Is4() || netip.MustParsePrefix("2000::/3").Contains(ip)
}

var privateRepository = regexp.MustCompile(`^(accounts/[1-9][0-9]*/[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12})@(sha256:[a-f0-9]{64})$`)

// Private is Tuist's own account image registry: a source on Host is pulled
// with Token, a pull-only token the server minted for that one repository.
// No other source ever sees it.
type Private struct {
	Host  string
	Token string
}

// Pull downloads a digest-pinned image into a NEW layout: an anonymous public
// one, or one on the private registry. It never consults Docker credentials,
// executes an image, or follows a layer's external URLs. maxBytes bounds the
// total encoded blobs, not the expanded tree.
func Pull(ctx context.Context, source, layout string, maxBytes int64, private *Private) error {
	client := PublicHTTPClient()
	defer client.CloseIdleConnections()
	return pull(ctx, client, source, layout, maxBytes, private)
}

func pull(ctx context.Context, client *http.Client, source, layout string, maxBytes int64, private *Private) (err error) {
	if len(source) > 512 || maxBytes <= 0 {
		return fmt.Errorf("invalid digest-pinned source or download limit")
	}
	var host, repo, digest, tokenURL, presetToken string
	if private != nil && private.Host != "" && strings.HasPrefix(source, private.Host+"/") {
		parts := privateRepository.FindStringSubmatch(strings.TrimPrefix(source, private.Host+"/"))
		if parts == nil || private.Token == "" {
			return fmt.Errorf("invalid private registry source or token")
		}
		host, repo, digest, presetToken = private.Host, parts[1], parts[2], private.Token
	} else {
		parts := publicSource.FindStringSubmatch(source)
		if parts == nil {
			return fmt.Errorf("invalid public digest-pinned source or download limit")
		}
		host, repo, digest = parts[1], parts[2], parts[3]
		tokenURL = "https://ghcr.io/token?" + url.Values{"service": {"ghcr.io"}, "scope": {"repository:" + repo + ":pull"}}.Encode()
		if host == "docker.io" {
			host = "registry-1.docker.io"
			tokenURL = "https://auth.docker.io/token?" + url.Values{"service": {"registry.docker.io"}, "scope": {"repository:" + repo + ":pull"}}.Encode()
		}
	}
	// Fixed token endpoints, not the arbitrary realm in a server challenge.
	get := func(endpoint, token string) (*http.Response, error) {
		req, err := http.NewRequestWithContext(ctx, http.MethodGet, endpoint, nil)
		if err != nil {
			return nil, fmt.Errorf("invalid registry endpoint")
		}
		req.Header.Set("Accept", strings.Join([]string{mediaOCIManifest, mediaOCIIndex, mediaDockerManifst, mediaDockerList}, ", "))
		if token != "" {
			req.Header.Set("Authorization", "Bearer "+token)
		}
		resp, err := client.Do(req)
		if err != nil {
			return nil, fmt.Errorf("registry request failed")
		}
		if resp.StatusCode != http.StatusOK {
			resp.Body.Close()
			return nil, fmt.Errorf("registry returned HTTP %d (anonymous pull required)", resp.StatusCode)
		}
		return resp, nil
	}
	var token struct {
		Token       string `json:"token"`
		AccessToken string `json:"access_token"`
	}
	token.Token = presetToken
	if token.Token == "" {
		resp, err := get(tokenURL, "")
		if err != nil {
			return err
		}
		raw, err := io.ReadAll(io.LimitReader(resp.Body, maxJSONBytes+1))
		resp.Body.Close()
		if err != nil || len(raw) > maxJSONBytes {
			return fmt.Errorf("invalid token response")
		}
		if json.Unmarshal(raw, &token) != nil {
			return fmt.Errorf("invalid token response")
		}
		if token.Token == "" {
			token.Token = token.AccessToken
		}
		if token.Token == "" {
			return fmt.Errorf("anonymous registry token unavailable")
		}
	}
	if err = os.Mkdir(layout, 0o700); err != nil {
		return err
	}
	defer func() {
		if err != nil {
			os.RemoveAll(layout)
		}
	}()
	if err = os.MkdirAll(filepath.Join(layout, "blobs", "sha256"), 0o700); err != nil {
		return err
	}
	remaining := maxBytes
	seen := map[string]descriptor{}
	fetch := func(d descriptor, manifest bool) (descriptor, error) {
		if !digestPattern.MatchString(d.Digest) || d.Size < 0 {
			return d, fmt.Errorf("invalid blob descriptor")
		}
		if old, ok := seen[d.Digest]; ok {
			if d.Size != 0 && old.Size != d.Size {
				return d, fmt.Errorf("conflicting blob sizes")
			}
			return old, nil
		}
		limit := d.Size
		kind := "blobs"
		if manifest {
			kind = "manifests"
			limit = min(maxJSONBytes, remaining)
		}
		if limit > remaining {
			return d, fmt.Errorf("image exceeds download limit")
		}
		r, err := get("https://"+host+"/v2/"+repo+"/"+kind+"/"+d.Digest, token.Token)
		if err != nil {
			return d, err
		}
		defer r.Body.Close()
		path, _ := blobPath(layout, d.Digest)
		f, err := os.OpenFile(path, os.O_WRONLY|os.O_CREATE|os.O_EXCL, 0o600)
		if err != nil {
			return d, err
		}
		h := sha256.New()
		n, copyErr := io.Copy(io.MultiWriter(f, h), io.LimitReader(r.Body, limit+1))
		closeErr := f.Close()
		if copyErr != nil || closeErr != nil || n > limit || (d.Size != 0 && n != d.Size) || "sha256:"+hex.EncodeToString(h.Sum(nil)) != d.Digest {
			return d, fmt.Errorf("blob failed size or digest verification")
		}
		d.Size = n
		remaining -= n
		if manifest {
			data, err := readLimited(path, maxJSONBytes)
			if err != nil {
				return d, err
			}
			var header struct {
				MediaType string `json:"mediaType"`
			}
			if json.Unmarshal(data, &header) != nil {
				return d, fmt.Errorf("invalid manifest")
			}
			d.MediaType = header.MediaType
		}
		seen[d.Digest] = d
		return d, nil
	}
	top, err := fetch(descriptor{Digest: digest}, true)
	if err != nil {
		return err
	}
	selected := top
	if top.MediaType == mediaOCIIndex || top.MediaType == mediaDockerList {
		var idx index
		if err := readJSONBlob(layout, top, &idx); err != nil {
			return err
		}
		var matches []descriptor
		for _, d := range idx.Manifests {
			if d.Platform != nil && d.Platform.OS == "linux" && d.Platform.Architecture == "amd64" {
				matches = append(matches, d)
			}
		}
		if len(matches) != 1 {
			return fmt.Errorf("source must contain exactly one linux/amd64 manifest")
		}
		selected, err = fetch(matches[0], true)
		if err != nil {
			return err
		}
	}
	if selected.MediaType != mediaOCIManifest && selected.MediaType != mediaDockerManifst {
		return fmt.Errorf("unsupported image manifest")
	}
	var m manifest
	if err = readJSONBlob(layout, selected, &m); err != nil {
		return err
	}
	if len(m.Layers) > 256 || m.Config.Size > maxJSONBytes {
		return fmt.Errorf("image exceeds manifest limits")
	}
	if _, err = fetch(m.Config, false); err != nil {
		return err
	}
	var config imageConfig
	if err = readJSONBlob(layout, m.Config, &config); err != nil {
		return err
	}
	if config.OS != "linux" || config.Architecture != "amd64" {
		return fmt.Errorf("image configuration is not linux/amd64")
	}
	for _, layer := range m.Layers {
		if _, err = layerCompression(layer.MediaType); err != nil {
			return err
		}
		if _, err = fetch(layer, false); err != nil {
			return err
		}
	}
	// Keep the requested index digest as the root, preserving the trust chain.
	raw, _ := json.Marshal(struct {
		Version   int          `json:"schemaVersion"`
		Manifests []descriptor `json:"manifests"`
	}{2, []descriptor{top}})
	if err = os.WriteFile(filepath.Join(layout, "index.json"), raw, 0o600); err != nil {
		return err
	}
	return os.WriteFile(filepath.Join(layout, "oci-layout"), []byte(`{"imageLayoutVersion":"1.0.0"}`), 0o600)
}
