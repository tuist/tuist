// Package registry reads the layers of a linux/amd64 image from an OCI
// distribution registry, anonymously or with the bearer token the registry's
// challenge names, which is how public ghcr.io images are read.
package registry

import (
	"context"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"hash"
	"io"
	"net/http"
	"net/url"
	"strings"
)

const (
	mediaOCIIndex      = "application/vnd.oci.image.index.v1+json"
	mediaDockerList    = "application/vnd.docker.distribution.manifest.list.v2+json"
	mediaOCIManifest   = "application/vnd.oci.image.manifest.v1+json"
	mediaDockerManifst = "application/vnd.docker.distribution.manifest.v2+json"

	maxManifestBytes = 4 << 20
)

// Ref is a parsed image reference: host/repository plus a tag or digest.
type Ref struct {
	Host       string
	Repository string
	// Reference is the tag or the "sha256:..." digest.
	Reference string
}

// ParseRef parses "host/repo:tag", "host/repo@sha256:..." or
// "host/repo:tag@sha256:..." (the digest wins). The host must be explicit.
func ParseRef(s string) (Ref, error) {
	host, rest, ok := strings.Cut(s, "/")
	if !ok || host == "" || rest == "" || !strings.ContainsAny(host, ".:") {
		return Ref{}, fmt.Errorf("image reference %q needs a registry host", s)
	}
	var ref Ref
	ref.Host = host
	if repo, digest, ok := strings.Cut(rest, "@"); ok {
		if !strings.HasPrefix(digest, "sha256:") || len(digest) != len("sha256:")+64 {
			return Ref{}, fmt.Errorf("image reference %q: bad digest", s)
		}
		ref.Reference = digest
		rest = repo
		if i := strings.LastIndex(rest, ":"); i >= 0 {
			rest = rest[:i]
		}
	} else if i := strings.LastIndex(rest, ":"); i >= 0 {
		ref.Reference = rest[i+1:]
		rest = rest[:i]
	}
	if ref.Reference == "" || rest == "" {
		return Ref{}, fmt.Errorf("image reference %q needs a repository and a tag or digest", s)
	}
	ref.Repository = rest
	return ref, nil
}

func (r Ref) String() string {
	sep := ":"
	if strings.HasPrefix(r.Reference, "sha256:") {
		sep = "@"
	}
	return r.Host + "/" + r.Repository + sep + r.Reference
}

// Layer is one layer of the resolved image, in application order.
type Layer struct {
	MediaType string `json:"mediaType"`
	Digest    string `json:"digest"`
	Size      int64  `json:"size"`
}

// Gzipped reports whether the layer is a gzip-compressed tar; otherwise it
// is an uncompressed one (Layers refuses other media types).
func (l Layer) Gzipped() bool { return !strings.HasSuffix(l.MediaType, ".tar") }

// Client reads one repository. The zero value is not usable; use New.
type Client struct {
	HTTP *http.Client
	// Scheme is "https" unless a test serves plain HTTP.
	Scheme string
	ref    Ref
	token  string
}

func New(httpClient *http.Client, ref Ref) *Client {
	return &Client{HTTP: httpClient, Scheme: "https", ref: ref}
}

// Layers resolves the reference to its linux/amd64 manifest and returns its
// layers.
func (c *Client) Layers(ctx context.Context) ([]Layer, error) {
	ref := c.ref.Reference
	for range 2 {
		body, mediaType, err := c.manifest(ctx, ref)
		if err != nil {
			return nil, err
		}
		switch mediaType {
		case mediaOCIIndex, mediaDockerList:
			var index struct {
				Manifests []struct {
					Digest   string `json:"digest"`
					Platform struct {
						OS           string `json:"os"`
						Architecture string `json:"architecture"`
					} `json:"platform"`
				} `json:"manifests"`
			}
			if err := json.Unmarshal(body, &index); err != nil {
				return nil, fmt.Errorf("decoding index of %s: %w", c.ref, err)
			}
			ref = ""
			for _, m := range index.Manifests {
				if m.Platform.OS == "linux" && m.Platform.Architecture == "amd64" {
					ref = m.Digest
					break
				}
			}
			if ref == "" {
				return nil, fmt.Errorf("%s has no linux/amd64 image", c.ref)
			}
		case mediaOCIManifest, mediaDockerManifst:
			var manifest struct {
				Layers []Layer `json:"layers"`
			}
			if err := json.Unmarshal(body, &manifest); err != nil {
				return nil, fmt.Errorf("decoding manifest of %s: %w", c.ref, err)
			}
			for _, l := range manifest.Layers {
				switch l.MediaType {
				case "application/vnd.oci.image.layer.v1.tar+gzip", "application/vnd.oci.image.layer.v1.tar",
					"application/vnd.docker.image.rootfs.diff.tar.gzip":
				default:
					return nil, fmt.Errorf("%s: layer %s has unsupported media type %q", c.ref, l.Digest, l.MediaType)
				}
				if _, err := digestHex(l.Digest); err != nil {
					return nil, err
				}
			}
			return manifest.Layers, nil
		default:
			return nil, fmt.Errorf("%s: unsupported manifest media type %q", c.ref, mediaType)
		}
	}
	return nil, fmt.Errorf("%s: index points at another index", c.ref)
}

// Blob opens a layer. Reading it to the end checks its size and SHA-256;
// a mismatch is the error of the read that reaches the end.
func (c *Client) Blob(ctx context.Context, layer Layer) (io.ReadCloser, error) {
	want, err := digestHex(layer.Digest)
	if err != nil {
		return nil, err
	}
	resp, err := c.get(ctx, "/blobs/"+layer.Digest, "")
	if err != nil {
		return nil, err
	}
	return &verified{body: resp.Body, hash: sha256.New(), want: want, size: layer.Size}, nil
}

func (c *Client) manifest(ctx context.Context, reference string) ([]byte, string, error) {
	accept := strings.Join([]string{mediaOCIIndex, mediaDockerList, mediaOCIManifest, mediaDockerManifst}, ", ")
	resp, err := c.get(ctx, "/manifests/"+reference, accept)
	if err != nil {
		return nil, "", err
	}
	defer resp.Body.Close()
	body, err := io.ReadAll(io.LimitReader(resp.Body, maxManifestBytes+1))
	if err != nil {
		return nil, "", fmt.Errorf("reading manifest of %s: %w", c.ref, err)
	}
	if len(body) > maxManifestBytes {
		return nil, "", fmt.Errorf("manifest of %s is too large", c.ref)
	}
	if strings.HasPrefix(reference, "sha256:") {
		sum := sha256.Sum256(body)
		if "sha256:"+hex.EncodeToString(sum[:]) != reference {
			return nil, "", fmt.Errorf("manifest %s of %s does not match its digest", reference, c.ref)
		}
	}
	mediaType, _, _ := strings.Cut(resp.Header.Get("Content-Type"), ";")
	if mediaType == "" {
		var probe struct {
			MediaType string `json:"mediaType"`
		}
		_ = json.Unmarshal(body, &probe)
		mediaType = probe.MediaType
	}
	return body, strings.TrimSpace(mediaType), nil
}

// get requests a repository path, answering one bearer challenge.
func (c *Client) get(ctx context.Context, path, accept string) (*http.Response, error) {
	target := c.Scheme + "://" + c.ref.Host + "/v2/" + c.ref.Repository + path
	for attempt := 0; ; attempt++ {
		req, err := http.NewRequestWithContext(ctx, http.MethodGet, target, nil)
		if err != nil {
			return nil, err
		}
		if accept != "" {
			req.Header.Set("Accept", accept)
		}
		if c.token != "" {
			req.Header.Set("Authorization", "Bearer "+c.token)
		}
		resp, err := c.HTTP.Do(req)
		if err != nil {
			return nil, fmt.Errorf("GET %s%s: %w", c.ref.Repository, path, err)
		}
		if resp.StatusCode == http.StatusUnauthorized && attempt == 0 {
			challenge := resp.Header.Get("WWW-Authenticate")
			resp.Body.Close()
			if err := c.authenticate(ctx, challenge); err != nil {
				return nil, err
			}
			continue
		}
		if resp.StatusCode != http.StatusOK {
			resp.Body.Close()
			return nil, fmt.Errorf("GET %s%s: %s", c.ref.Repository, path, resp.Status)
		}
		return resp, nil
	}
}

func (c *Client) authenticate(ctx context.Context, challenge string) error {
	scheme, params, _ := strings.Cut(challenge, " ")
	if !strings.EqualFold(scheme, "Bearer") {
		return fmt.Errorf("%s: registry asks for %q authentication", c.ref, scheme)
	}
	fields := map[string]string{}
	for _, part := range splitChallenge(params) {
		k, v, ok := strings.Cut(part, "=")
		if ok {
			fields[strings.ToLower(strings.TrimSpace(k))] = strings.Trim(strings.TrimSpace(v), `"`)
		}
	}
	realm, err := url.Parse(fields["realm"])
	if err != nil || realm.Host == "" || (realm.Scheme != "https" && realm.Scheme != c.Scheme) {
		return fmt.Errorf("%s: bad token realm %q", c.ref, fields["realm"])
	}
	q := realm.Query()
	if fields["service"] != "" {
		q.Set("service", fields["service"])
	}
	q.Set("scope", "repository:"+c.ref.Repository+":pull")
	realm.RawQuery = q.Encode()
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, realm.String(), nil)
	if err != nil {
		return err
	}
	resp, err := c.HTTP.Do(req)
	if err != nil {
		return fmt.Errorf("%s: requesting a token: %w", c.ref, err)
	}
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		return fmt.Errorf("%s: requesting a token: %s", c.ref, resp.Status)
	}
	var token struct {
		Token       string `json:"token"`
		AccessToken string `json:"access_token"`
	}
	if err := json.NewDecoder(io.LimitReader(resp.Body, 1<<20)).Decode(&token); err != nil {
		return fmt.Errorf("%s: decoding the token: %w", c.ref, err)
	}
	c.token = token.Token
	if c.token == "" {
		c.token = token.AccessToken
	}
	if c.token == "" {
		return fmt.Errorf("%s: the registry answered no token", c.ref)
	}
	return nil
}

// splitChallenge splits a challenge's parameters on the commas outside
// quotes (a scope can hold commas).
func splitChallenge(s string) []string {
	var parts []string
	quoted, start := false, 0
	for i, r := range s {
		switch {
		case r == '"':
			quoted = !quoted
		case r == ',' && !quoted:
			parts = append(parts, s[start:i])
			start = i + 1
		}
	}
	return append(parts, s[start:])
}

func digestHex(digest string) (string, error) {
	hexPart, ok := strings.CutPrefix(digest, "sha256:")
	if !ok || len(hexPart) != 64 {
		return "", fmt.Errorf("unsupported digest %q", digest)
	}
	if _, err := hex.DecodeString(hexPart); err != nil {
		return "", fmt.Errorf("unsupported digest %q", digest)
	}
	return hexPart, nil
}

// ErrDigest is returned by a blob read whose content does not match.
var ErrDigest = errors.New("blob does not match its digest")

type verified struct {
	body io.ReadCloser
	hash hash.Hash
	want string
	size int64
	read int64
}

func (v *verified) Read(p []byte) (int, error) {
	n, err := v.body.Read(p)
	v.hash.Write(p[:n])
	v.read += int64(n)
	if v.read > v.size {
		return n, fmt.Errorf("%w: more than its %d bytes", ErrDigest, v.size)
	}
	if errors.Is(err, io.EOF) {
		if v.read != v.size || hex.EncodeToString(v.hash.Sum(nil)) != v.want {
			return n, fmt.Errorf("%w: sha256:%s", ErrDigest, v.want)
		}
	}
	return n, err
}

func (v *verified) Close() error { return v.body.Close() }
