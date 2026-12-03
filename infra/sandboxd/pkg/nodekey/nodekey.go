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
// TuistWeb.Internal.SandboxNodeKeysController is the wire contract. Transport
// picks v2 (X25519 only, the default), v3 (hybrid X25519 + ML-KEM-768, whose
// key joins the audience; a response without its ML-KEM ciphertext is
// refused) or v3-fallback (v3, repeated over v2 when the server answers 401,
// as one that predates v3 does), exactly as volumekeys documents.
package nodekey

import (
	"bytes"
	"context"
	"crypto/aes"
	"crypto/cipher"
	"crypto/ecdh"
	"crypto/hkdf"
	"crypto/mlkem"
	"crypto/rand"
	"crypto/sha256"
	"crypto/tls"
	"crypto/x509"
	"encoding/base64"
	"encoding/binary"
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
	TransportInfo  = "kura-volume-key-transport/v3"
	// ClassicalTransportInfo is the HKDF info of the X25519-only v2 transport.
	ClassicalTransportInfo = "kura-volume-key-transport/v2"
	KeySize                = 32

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

// Transport is the key-transport protocol a client speaks.
type Transport string

const (
	TransportV2         Transport = "v2"
	TransportV3Fallback Transport = "v3-fallback"
	TransportV3         Transport = "v3"
)

// ParseTransport resolves KEY_TRANSPORT and KEY_TRANSPORT_PERCENT for node,
// as volumekeys.ParseTransport does: empty is v2, and nodes outside the
// percent share, by NodeBucket, keep v2.
func ParseTransport(mode, percent, node string) (Transport, error) {
	transport := Transport(strings.TrimSpace(mode))
	switch transport {
	case "":
		return TransportV2, nil
	case TransportV2, TransportV3Fallback, TransportV3:
	default:
		return "", fmt.Errorf("KEY_TRANSPORT %q is not v2, v3-fallback or v3", mode)
	}
	share := 100
	if percent = strings.TrimSpace(percent); percent != "" {
		var err error
		if share, err = strconv.Atoi(percent); err != nil || share < 0 || share > 100 {
			return "", fmt.Errorf("KEY_TRANSPORT_PERCENT %q is not an integer from 0 to 100", percent)
		}
	}
	if transport != TransportV2 && NodeBucket(node) >= share {
		return TransportV2, nil
	}
	return transport, nil
}

// NodeBucket places node in one of 100 stable buckets: the first four bytes
// of SHA-256(node), big-endian, modulo 100.
func NodeBucket(node string) int {
	sum := sha256.Sum256([]byte(node))
	return int(binary.BigEndian.Uint32(sum[:4]) % 100)
}

// Audience is the token audience that authorizes a request for clientPublic
// and mlkemPublic: SHA-256(clientPublic || mlkemPublic). A v2 request has no
// mlkemPublic, so its audience is SHA-256(clientPublic).
func Audience(clientPublic, mlkemPublic []byte) string {
	h := sha256.New()
	h.Write(clientPublic)
	h.Write(mlkemPublic)
	return AudiencePrefix + hex.EncodeToString(h.Sum(nil))
}

// ClassicalSealingKey is the v2 key: HKDF-SHA256(ikm = X25519(ephemeral) ||
// X25519(static), salt = server ephemeral public || client public || server
// static public, info = "kura-volume-key-transport/v2").
func ClassicalSealingKey(ephemeralShared, staticShared, serverEphemeral, clientPublic, serverStatic []byte) ([]byte, error) {
	ikm := concat(ephemeralShared, staticShared)
	defer clear(ikm)
	return hkdf.Key(sha256.New, ikm, concat(serverEphemeral, clientPublic, serverStatic), ClassicalTransportInfo, 32)
}

// Secrets are the inputs of the hybrid v3 sealing key.
type Secrets struct {
	MLKEMShared, EphemeralShared, StaticShared  []byte
	ServerEphemeral, ClientPublic, ServerStatic []byte
	MLKEMPublic, MLKEMCiphertext                []byte
}

// SealingKey derives the AES-256-GCM key both sides use
// (Tuist.Kura.VolumeKeys.hybrid_sealing_key/1):
// HKDF-SHA256(ikm = ML-KEM shared || X25519(ephemeral) || X25519(static),
// salt = server ephemeral public || client public || server static public
// || ML-KEM encapsulation key || ML-KEM ciphertext,
// info = "kura-volume-key-transport/v3").
func SealingKey(s Secrets) ([]byte, error) {
	ikm := concat(s.MLKEMShared, s.EphemeralShared, s.StaticShared)
	defer clear(ikm)
	salt := concat(s.ServerEphemeral, s.ClientPublic, s.ServerStatic, s.MLKEMPublic, s.MLKEMCiphertext)
	return hkdf.Key(sha256.New, ikm, salt, TransportInfo, 32)
}

func concat(parts ...[]byte) []byte {
	var n int
	for _, part := range parts {
		n += len(part)
	}
	out := make([]byte, 0, n)
	for _, part := range parts {
		out = append(out, part...)
	}
	return out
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
	Transport    Transport // empty is v2
	// Warn reports a v3-fallback request repeated over v2; nil discards it.
	Warn func(msg string, args ...any)
}

// unauthorized is a 401 from the key service: permanent, and the signal for
// v3-fallback to repeat the request over v2.
type unauthorized struct{ error }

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
	switch c.Transport {
	case TransportV3:
		return c.exchange(ctx, true)
	case TransportV3Fallback:
		key, version, err := c.exchange(ctx, true)
		var refused unauthorized
		if !errors.As(err, &refused) {
			return key, version, err
		}
		if c.Warn != nil {
			c.Warn("key service refused the v3 transport; retrying over v2", "error", err)
		}
		return c.exchange(ctx, false)
	default:
		return c.exchange(ctx, false)
	}
}

func (c *Client) exchange(ctx context.Context, hybrid bool) ([]byte, int, error) {
	ctx, cancel := context.WithTimeout(ctx, 15*time.Second)
	defer cancel()

	private, err := ecdh.X25519().GenerateKey(rand.Reader)
	if err != nil {
		return nil, 0, err
	}
	clientPublic := private.PublicKey().Bytes()
	request := map[string]string{
		"public_key":        base64.StdEncoding.EncodeToString(clientPublic),
		"server_public_key": base64.StdEncoding.EncodeToString(c.ServerPublic.Bytes()),
	}
	var decapsulationKey *mlkem.DecapsulationKey768
	var mlkemPublic []byte
	if hybrid {
		if decapsulationKey, err = mlkem.GenerateKey768(); err != nil {
			return nil, 0, err
		}
		mlkemPublic = decapsulationKey.EncapsulationKey().Bytes()
		request["mlkem_public_key"] = base64.StdEncoding.EncodeToString(mlkemPublic)
	}
	bearer, err := c.Tokens.Token(ctx, Audience(clientPublic, mlkemPublic))
	if err != nil {
		return nil, 0, err
	}
	body, _ := json.Marshal(request)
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
		if resp.StatusCode == http.StatusUnauthorized {
			return nil, 0, Permanent{unauthorized{err}}
		}
		return nil, 0, Permanent{err}
	}
	var sealed struct {
		KeyVersion         int    `json:"key_version"`
		EphemeralPublicKey string `json:"ephemeral_public_key"`
		Nonce              string `json:"nonce"`
		Ciphertext         string `json:"ciphertext"`
		MLKEMCiphertext    string `json:"mlkem_ciphertext"`
	}
	if err := json.Unmarshal(payload, &sealed); err != nil || sealed.KeyVersion <= 0 {
		return nil, 0, Permanent{fmt.Errorf("malformed key-service response")}
	}
	key, err := open(private, decapsulationKey, c.ServerPublic, c.Node, sealed.KeyVersion, sealed.EphemeralPublicKey, sealed.Nonce, sealed.Ciphertext, sealed.MLKEMCiphertext)
	if err != nil {
		return nil, 0, Permanent{fmt.Errorf("open node key: %w", err)}
	}
	return key, sealed.KeyVersion, nil
}

// open opens a v3 response when decapsulationKey is set and a v2 one when it
// is nil.
func open(private *ecdh.PrivateKey, decapsulationKey *mlkem.DecapsulationKey768, serverStatic *ecdh.PublicKey, node string, version int, ephemeralB64, nonceB64, ciphertextB64, mlkemCiphertextB64 string) ([]byte, error) {
	// A v3 request answered without an ML-KEM ciphertext is refused rather
	// than opened with the classical v2 derivation.
	if decapsulationKey != nil && mlkemCiphertextB64 == "" {
		return nil, errors.New("response has no mlkem_ciphertext; the key service did not use the hybrid transport")
	}
	ephemeralBytes, err1 := base64.StdEncoding.DecodeString(ephemeralB64)
	nonce, err2 := base64.StdEncoding.DecodeString(nonceB64)
	ciphertext, err3 := base64.StdEncoding.DecodeString(ciphertextB64)
	if err := errors.Join(err1, err2, err3); err != nil {
		return nil, err
	}
	var mlkemShared, mlkemCiphertext []byte
	if decapsulationKey != nil {
		var err error
		if mlkemCiphertext, err = base64.StdEncoding.DecodeString(mlkemCiphertextB64); err != nil {
			return nil, err
		}
		if mlkemShared, err = decapsulationKey.Decapsulate(mlkemCiphertext); err != nil {
			return nil, err
		}
		defer clear(mlkemShared)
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
	var sealingKey []byte
	if decapsulationKey != nil {
		sealingKey, err = SealingKey(Secrets{
			MLKEMShared:     mlkemShared,
			EphemeralShared: ephemeralShared,
			StaticShared:    staticShared,
			ServerEphemeral: ephemeralBytes,
			ClientPublic:    private.PublicKey().Bytes(),
			ServerStatic:    serverStatic.Bytes(),
			MLKEMPublic:     decapsulationKey.EncapsulationKey().Bytes(),
			MLKEMCiphertext: mlkemCiphertext,
		})
	} else {
		sealingKey, err = ClassicalSealingKey(ephemeralShared, staticShared, ephemeralBytes, private.PublicKey().Bytes(), serverStatic.Bytes())
	}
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
