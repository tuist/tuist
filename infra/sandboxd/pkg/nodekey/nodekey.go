// Package nodekey fetches the key of the node's encrypted /data/sandboxes
// from the Tuist server (POST /_internal/sandboxes/node-key), end to end and
// independent of the TLS terminators on the path:
//
//   - Each request carries a fresh X25519 public key and a ServiceAccount
//     token bound to this pod, minted for an audience naming that key's hash,
//     so a terminator replaying the token with its own key fails.
//   - The server seals the key with its ephemeral key and a static key pinned
//     here, so only the key service can produce a response that opens.
//
// The sealing is Kura's volume-key transport (infra/kura-volumes-csi
// internal/volumekeys) with "sandbox-node/<node>" in place of the volume id;
// TuistWeb.Internal.SandboxNodeKeysController is the wire contract.
package nodekey

import (
	"bytes"
	"context"
	"crypto/aes"
	"crypto/cipher"
	"crypto/ecdh"
	"crypto/hkdf"
	"crypto/rand"
	"crypto/sha256"
	"crypto/tls"
	"crypto/x509"
	"encoding/base64"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net"
	"net/http"
	"os"
	"strconv"
	"strings"
	"time"
)

const (
	Path           = "/_internal/sandboxes/node-key"
	AudiencePrefix = "sandbox-node-keys.tuist.dev/v1/"
	TransportInfo  = "kura-volume-key-transport/v2"
	KeySize        = 32

	// The TokenRequest minimum; the admission policy rejects longer ones.
	tokenLifetime    = 600
	maxResponseBytes = 64 << 10
)

// Permanent marks an error retrying cannot fix (refused credentials, a
// response that does not open).
type Permanent struct{ Err error }

func (e Permanent) Error() string { return e.Err.Error() }
func (e Permanent) Unwrap() error { return e.Err }

// TokenSource mints a ServiceAccount token for exactly one audience.
type TokenSource interface {
	Token(ctx context.Context, audience string) (string, error)
}

// Audience is the token audience that authorizes a request for clientPublic.
func Audience(clientPublic []byte) string {
	sum := sha256.Sum256(clientPublic)
	return AudiencePrefix + hex.EncodeToString(sum[:])
}

// AAD authenticates the node and the key version the key belongs to.
func AAD(node string, keyVersion int) []byte {
	return []byte("sandbox-node/" + node + "\x00" + strconv.Itoa(keyVersion))
}

// ParseServerPublicKey decodes the pinned base64 X25519 key-service key.
func ParseServerPublicKey(encoded string) (*ecdh.PublicKey, error) {
	raw, err := base64.StdEncoding.DecodeString(strings.TrimSpace(encoded))
	if err != nil {
		return nil, fmt.Errorf("decode key-service public key: %w", err)
	}
	return ecdh.X25519().NewPublicKey(raw)
}

type Client struct {
	Endpoint     string // server base URL
	ServerPublic *ecdh.PublicKey
	Tokens       TokenSource
	Node         string // the node the pod runs on; the server binds the key to the token's node
	HTTP         *http.Client
}

// Fetch returns the node's 32-byte key and its version, retrying transient
// failures until ctx ends. Callers zero the key after use.
func (c *Client) Fetch(ctx context.Context) ([]byte, int, error) {
	delay := time.Second
	for {
		key, version, err := c.fetchOnce(ctx)
		if err == nil {
			return key, version, nil
		}
		var permanent Permanent
		if errors.As(err, &permanent) {
			return nil, 0, err
		}
		select {
		case <-ctx.Done():
			return nil, 0, fmt.Errorf("fetch node key: %w (last error: %v)", ctx.Err(), err)
		case <-time.After(delay):
		}
		delay = min(delay*2, 30*time.Second)
	}
}

func (c *Client) fetchOnce(ctx context.Context) ([]byte, int, error) {
	ctx, cancel := context.WithTimeout(ctx, 15*time.Second)
	defer cancel()

	private, err := ecdh.X25519().GenerateKey(rand.Reader)
	if err != nil {
		return nil, 0, err
	}
	clientPublic := private.PublicKey().Bytes()
	bearer, err := c.Tokens.Token(ctx, Audience(clientPublic))
	if err != nil {
		return nil, 0, err
	}
	body, _ := json.Marshal(map[string]string{
		"public_key":        base64.StdEncoding.EncodeToString(clientPublic),
		"server_public_key": base64.StdEncoding.EncodeToString(c.ServerPublic.Bytes()),
	})
	req, err := http.NewRequestWithContext(ctx, http.MethodPost, strings.TrimRight(c.Endpoint, "/")+Path, bytes.NewReader(body))
	if err != nil {
		return nil, 0, Permanent{err}
	}
	req.Header.Set("Content-Type", "application/json")
	req.Header.Set("Authorization", "Bearer "+bearer)
	httpClient := c.HTTP
	if httpClient == nil {
		httpClient = http.DefaultClient
	}
	resp, err := httpClient.Do(req)
	if err != nil {
		return nil, 0, err
	}
	defer resp.Body.Close()
	payload, err := io.ReadAll(io.LimitReader(resp.Body, maxResponseBytes))
	if err != nil {
		return nil, 0, err
	}
	if resp.StatusCode != http.StatusOK {
		err := fmt.Errorf("key service returned %d: %s", resp.StatusCode, strings.TrimSpace(string(payload[:min(len(payload), 256)])))
		if resp.StatusCode >= 500 || resp.StatusCode == http.StatusTooManyRequests {
			return nil, 0, err
		}
		return nil, 0, Permanent{err}
	}
	var sealed struct {
		KeyVersion         int    `json:"key_version"`
		EphemeralPublicKey string `json:"ephemeral_public_key"`
		Nonce              string `json:"nonce"`
		Ciphertext         string `json:"ciphertext"`
	}
	if err := json.Unmarshal(payload, &sealed); err != nil || sealed.KeyVersion <= 0 {
		return nil, 0, Permanent{fmt.Errorf("malformed key-service response")}
	}
	key, err := open(private, c.ServerPublic, c.Node, sealed.KeyVersion, sealed.EphemeralPublicKey, sealed.Nonce, sealed.Ciphertext)
	if err != nil {
		return nil, 0, Permanent{fmt.Errorf("open node key: %w", err)}
	}
	return key, sealed.KeyVersion, nil
}

func open(private *ecdh.PrivateKey, serverStatic *ecdh.PublicKey, node string, version int, ephemeralB64, nonceB64, ciphertextB64 string) ([]byte, error) {
	ephemeralBytes, err1 := base64.StdEncoding.DecodeString(ephemeralB64)
	nonce, err2 := base64.StdEncoding.DecodeString(nonceB64)
	ciphertext, err3 := base64.StdEncoding.DecodeString(ciphertextB64)
	if err := errors.Join(err1, err2, err3); err != nil {
		return nil, err
	}
	ephemeral, err := ecdh.X25519().NewPublicKey(ephemeralBytes)
	if err != nil {
		return nil, err
	}
	ephemeralShared, err := private.ECDH(ephemeral)
	if err != nil {
		return nil, err
	}
	defer clear(ephemeralShared)
	staticShared, err := private.ECDH(serverStatic)
	if err != nil {
		return nil, err
	}
	defer clear(staticShared)
	ikm := append(append(make([]byte, 0, 64), ephemeralShared...), staticShared...)
	defer clear(ikm)
	salt := append(append(append(make([]byte, 0, 96), ephemeralBytes...), private.PublicKey().Bytes()...), serverStatic.Bytes()...)
	sealingKey, err := hkdf.Key(sha256.New, ikm, salt, TransportInfo, 32)
	if err != nil {
		return nil, err
	}
	defer clear(sealingKey)
	block, err := aes.NewCipher(sealingKey)
	if err != nil {
		return nil, err
	}
	gcm, err := cipher.NewGCM(block)
	if err != nil {
		return nil, err
	}
	if len(nonce) != gcm.NonceSize() {
		return nil, fmt.Errorf("nonce is %d bytes", len(nonce))
	}
	key, err := gcm.Open(nil, nonce, ciphertext, AAD(node, version))
	if err != nil {
		return nil, err
	}
	if len(key) != KeySize {
		clear(key)
		return nil, fmt.Errorf("node key is %d bytes, want %d", len(key), KeySize)
	}
	return key, nil
}

// PodTokens mints tokens for the pod's own ServiceAccount through the
// Kubernetes TokenRequest API, bound to the pod so the server reads the node
// from the token. It authenticates to the API server with the projected
// token at TokenPath.
type PodTokens struct {
	APIServer      string // https://host:port
	HTTP           *http.Client
	TokenPath      string
	Namespace      string
	ServiceAccount string
	PodName        string
	PodUID         string
}

// InClusterPodTokens reads the API server address and CA from the pod's
// environment and the projected volume at dir (token and ca.crt).
func InClusterPodTokens(dir, namespace, serviceAccount, podName, podUID string) (*PodTokens, error) {
	host, port := os.Getenv("KUBERNETES_SERVICE_HOST"), os.Getenv("KUBERNETES_SERVICE_PORT")
	if host == "" || port == "" {
		return nil, errors.New("KUBERNETES_SERVICE_HOST and KUBERNETES_SERVICE_PORT are not set")
	}
	ca, err := os.ReadFile(dir + "/ca.crt")
	if err != nil {
		return nil, fmt.Errorf("read cluster CA: %w", err)
	}
	pool := x509.NewCertPool()
	if !pool.AppendCertsFromPEM(ca) {
		return nil, errors.New("cluster CA has no certificates")
	}
	if namespace == "" || serviceAccount == "" || podName == "" || podUID == "" {
		return nil, errors.New("namespace, service account, pod name and pod UID are required")
	}
	return &PodTokens{
		APIServer: "https://" + net.JoinHostPort(host, port),
		HTTP: &http.Client{
			Timeout:   10 * time.Second,
			Transport: &http.Transport{TLSClientConfig: &tls.Config{RootCAs: pool, MinVersion: tls.VersionTLS12}},
		},
		TokenPath: dir + "/token", Namespace: namespace, ServiceAccount: serviceAccount, PodName: podName, PodUID: podUID,
	}, nil
}

// NodeLabel returns the value of label on node, "" when the node lacks it.
func (s *PodTokens) NodeLabel(ctx context.Context, node, label string) (string, error) {
	apiToken, err := os.ReadFile(s.TokenPath)
	if err != nil {
		return "", fmt.Errorf("read service account token: %w", err)
	}
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, s.APIServer+"/api/v1/nodes/"+node, nil)
	if err != nil {
		return "", err
	}
	req.Header.Set("Authorization", "Bearer "+strings.TrimSpace(string(apiToken)))
	resp, err := s.HTTP.Do(req)
	if err != nil {
		return "", err
	}
	defer resp.Body.Close()
	payload, _ := io.ReadAll(io.LimitReader(resp.Body, 4<<20))
	if resp.StatusCode/100 != 2 {
		return "", fmt.Errorf("reading node %s returned %d: %s", node, resp.StatusCode, strings.TrimSpace(string(payload[:min(len(payload), 256)])))
	}
	var response struct {
		Metadata struct {
			Labels map[string]string `json:"labels"`
		} `json:"metadata"`
	}
	if err := json.Unmarshal(payload, &response); err != nil {
		return "", fmt.Errorf("reading node %s: %w", node, err)
	}
	return response.Metadata.Labels[label], nil
}

func (s *PodTokens) Token(ctx context.Context, audience string) (string, error) {
	apiToken, err := os.ReadFile(s.TokenPath)
	if err != nil {
		return "", Permanent{fmt.Errorf("read service account token: %w", err)}
	}
	body, _ := json.Marshal(map[string]any{
		"apiVersion": "authentication.k8s.io/v1",
		"kind":       "TokenRequest",
		"spec": map[string]any{
			"audiences":         []string{audience},
			"expirationSeconds": tokenLifetime,
			"boundObjectRef":    map[string]string{"apiVersion": "v1", "kind": "Pod", "name": s.PodName, "uid": s.PodUID},
		},
	})
	url := fmt.Sprintf("%s/api/v1/namespaces/%s/serviceaccounts/%s/token", s.APIServer, s.Namespace, s.ServiceAccount)
	req, err := http.NewRequestWithContext(ctx, http.MethodPost, url, bytes.NewReader(body))
	if err != nil {
		return "", Permanent{err}
	}
	req.Header.Set("Authorization", "Bearer "+strings.TrimSpace(string(apiToken)))
	req.Header.Set("Content-Type", "application/json")
	resp, err := s.HTTP.Do(req)
	if err != nil {
		return "", err
	}
	defer resp.Body.Close()
	payload, _ := io.ReadAll(io.LimitReader(resp.Body, 1<<20))
	if resp.StatusCode/100 != 2 {
		err := fmt.Errorf("token request returned %d: %s", resp.StatusCode, strings.TrimSpace(string(payload[:min(len(payload), 256)])))
		if resp.StatusCode >= 500 || resp.StatusCode == http.StatusTooManyRequests {
			return "", err
		}
		return "", Permanent{err}
	}
	var response struct {
		Status struct {
			Token string `json:"token"`
		} `json:"status"`
	}
	if err := json.Unmarshal(payload, &response); err != nil || response.Status.Token == "" {
		return "", errors.New("token request returned no token")
	}
	return response.Status.Token, nil
}
