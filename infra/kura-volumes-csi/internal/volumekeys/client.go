// Package volumekeys fetches Kura volume passphrases from the Tuist server
// end to end, independent of the TLS terminators on the path:
//
//   - Each request carries a fresh X25519 public key and a pod-bound
//     ServiceAccount token minted for an audience naming that key's hash. A
//     terminator replaying the token with its own key fails authentication.
//   - The server seals the passphrase with its ephemeral key and a static key
//     pinned here, so only the key service can produce a response that opens.
//     The key version is authenticated with the volume id.
//
// Transport selects the protocol. v2 (the default) is X25519 only. v3 adds a
// fresh ML-KEM-768 key whose hash joins the audience, and mixes an ML-KEM
// shared secret into the sealing key, so recorded traffic stays secret unless
// both X25519 and ML-KEM-768 are broken; a v3 response without its ML-KEM
// ciphertext is refused, never opened classically. v3-fallback asks for v3
// and repeats the request over v2 when the key service answers 401, which is
// what a server that predates v3 answers: it keeps a server rollback from
// taking nodes down while the rollout is reversible, at the cost of letting an
// active man in the middle force v2.
package volumekeys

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
	"encoding/base64"
	"encoding/binary"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"log/slog"
	"net/http"
	"strconv"
	"strings"
	"time"

	"google.golang.org/grpc/codes"
	"google.golang.org/grpc/status"
)

const (
	Path          = "/_internal/kura/volume-keys"
	TransportInfo = "kura-volume-key-transport/v3"
	// ClassicalTransportInfo is the HKDF info of the X25519-only v2 transport.
	ClassicalTransportInfo = "kura-volume-key-transport/v2"
	AudiencePrefix         = "kura-volume-keys.tuist.dev/v2/"
	KeySize                = 32

	requestTimeout   = 15 * time.Second
	maxResponseBytes = 64 << 10
)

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

// ParseTransport resolves KEY_TRANSPORT and KEY_TRANSPORT_PERCENT for node.
// An empty mode is v2. A percent below 100 keeps the nodes outside that
// share, chosen by a hash of the node name so a node keeps its choice across
// restarts, on v2.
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
// of SHA-256(node), big-endian, modulo 100. sandboxd's nodekey uses the same.
func NodeBucket(node string) int {
	sum := sha256.Sum256([]byte(node))
	return int(binary.BigEndian.Uint32(sum[:4]) % 100)
}

type Client struct {
	endpoint     string
	serverPublic *ecdh.PublicKey
	transport    Transport
	tokens       TokenSource
	http         *http.Client
	attempts     int
	backoff      time.Duration
	logger       *slog.Logger
}

type Option func(*Client)

func WithHTTPClient(c *http.Client) Option { return func(cl *Client) { cl.http = c } }

func WithRetry(attempts int, backoff time.Duration) Option {
	return func(cl *Client) { cl.attempts, cl.backoff = attempts, backoff }
}

func WithLogger(l *slog.Logger) Option { return func(cl *Client) { cl.logger = l } }

// WithTransport selects the protocol; the default is v2.
func WithTransport(t Transport) Option { return func(cl *Client) { cl.transport = t } }

// ParseServerPublicKey decodes the pinned base64 X25519 key-service key.
func ParseServerPublicKey(encoded string) (*ecdh.PublicKey, error) {
	raw, err := base64.StdEncoding.DecodeString(strings.TrimSpace(encoded))
	if err != nil {
		return nil, fmt.Errorf("decode key-service public key: %w", err)
	}
	key, err := ecdh.X25519().NewPublicKey(raw)
	if err != nil {
		return nil, fmt.Errorf("key-service public key: %w", err)
	}
	return key, nil
}

func New(baseURL string, serverPublic *ecdh.PublicKey, tokens TokenSource, opts ...Option) *Client {
	c := &Client{
		endpoint:     strings.TrimRight(baseURL, "/") + Path,
		serverPublic: serverPublic,
		transport:    TransportV2,
		tokens:       tokens,
		http:         &http.Client{},
		attempts:     4,
		backoff:      time.Second,
		logger:       slog.New(slog.DiscardHandler),
	}
	for _, opt := range opts {
		opt(c)
	}
	return c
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

type request struct {
	VolumeID        string `json:"volume_id"`
	PublicKey       string `json:"public_key"`
	ServerPublicKey string `json:"server_public_key"`
	KeyVersion      int    `json:"key_version,omitempty"`
	MLKEMPublicKey  string `json:"mlkem_public_key,omitempty"`
}

type response struct {
	KeyVersion         int    `json:"key_version"`
	EphemeralPublicKey string `json:"ephemeral_public_key"`
	Nonce              string `json:"nonce"`
	Ciphertext         string `json:"ciphertext"`
	MLKEMCiphertext    string `json:"mlkem_ciphertext"`
}

// unauthorizedError is a 401 from the key service. It surfaces as
// PermissionDenied; v3-fallback repeats the request over v2 on it.
type unauthorizedError struct{ err error }

func (e unauthorizedError) Error() string { return e.err.Error() }
func (e unauthorizedError) GRPCStatus() *status.Status {
	return status.New(codes.PermissionDenied, e.err.Error())
}

type retryableError struct{ err error }

func (e retryableError) Error() string { return e.err.Error() }
func (e retryableError) Unwrap() error { return e.err }

// Retryable marks a TokenSource failure as transient.
func Retryable(err error) error { return retryableError{err} }

// Fetch returns the volume's 32-byte passphrase and the key version it was
// derived under. version 0 asks for the account's active key; any other value
// pins that version. Callers zero the passphrase after use.
func (c *Client) Fetch(ctx context.Context, volumeID string, version int) ([]byte, int, error) {
	if version < 0 {
		return nil, 0, status.Errorf(codes.InvalidArgument, "key version %d is negative", version)
	}
	if c.serverPublic == nil {
		return nil, 0, status.Error(codes.FailedPrecondition, "no key-service public key is pinned")
	}
	var lastErr error
	delay := c.backoff
	for attempt := 1; attempt <= c.attempts; attempt++ {
		key, keyVersion, err := c.fetchOnce(ctx, volumeID, version)
		if err == nil {
			return key, keyVersion, nil
		}
		var retryable retryableError
		if !errors.As(err, &retryable) {
			return nil, 0, err
		}
		lastErr = retryable.err
		if attempt == c.attempts {
			break
		}
		c.logger.Warn("volume key fetch failed, retrying", "volume_id", volumeID, "attempt", attempt, "error", lastErr)
		select {
		case <-ctx.Done():
			return nil, 0, status.Errorf(codes.Unavailable, "fetch volume key: %v (last error: %v)", ctx.Err(), lastErr)
		case <-time.After(delay):
		}
		delay *= 2
	}
	return nil, 0, status.Errorf(codes.Unavailable, "fetch volume key: %v", lastErr)
}

func (c *Client) fetchOnce(ctx context.Context, volumeID string, version int) ([]byte, int, error) {
	switch c.transport {
	case TransportV3:
		return c.exchange(ctx, volumeID, version, true)
	case TransportV3Fallback:
		key, keyVersion, err := c.exchange(ctx, volumeID, version, true)
		var unauthorized unauthorizedError
		if !errors.As(err, &unauthorized) {
			return key, keyVersion, err
		}
		c.logger.Warn("key service refused the v3 transport; retrying over v2", "volume_id", volumeID, "error", err)
		return c.exchange(ctx, volumeID, version, false)
	default:
		return c.exchange(ctx, volumeID, version, false)
	}
}

func (c *Client) exchange(ctx context.Context, volumeID string, version int, hybrid bool) ([]byte, int, error) {
	ctx, cancel := context.WithTimeout(ctx, requestTimeout)
	defer cancel()

	private, err := ecdh.X25519().GenerateKey(rand.Reader)
	if err != nil {
		return nil, 0, status.Errorf(codes.Internal, "generate ephemeral key: %v", err)
	}
	clientPublic := private.PublicKey().Bytes()
	var decapsulationKey *mlkem.DecapsulationKey768
	var mlkemPublic []byte
	if hybrid {
		if decapsulationKey, err = mlkem.GenerateKey768(); err != nil {
			return nil, 0, status.Errorf(codes.Internal, "generate ML-KEM-768 key: %v", err)
		}
		mlkemPublic = decapsulationKey.EncapsulationKey().Bytes()
	}
	bearer, err := c.tokens.Token(ctx, Audience(clientPublic, mlkemPublic))
	if err != nil {
		var retryable retryableError
		if errors.As(err, &retryable) {
			return nil, 0, err
		}
		return nil, 0, status.Errorf(codes.PermissionDenied, "mint key-service token: %v", err)
	}
	body, err := json.Marshal(request{
		VolumeID:        volumeID,
		PublicKey:       base64.StdEncoding.EncodeToString(clientPublic),
		ServerPublicKey: base64.StdEncoding.EncodeToString(c.serverPublic.Bytes()),
		KeyVersion:      version,
		MLKEMPublicKey:  encodeOptional(mlkemPublic),
	})
	if err != nil {
		return nil, 0, status.Errorf(codes.Internal, "encode request: %v", err)
	}

	req, err := http.NewRequestWithContext(ctx, http.MethodPost, c.endpoint, bytes.NewReader(body))
	if err != nil {
		return nil, 0, status.Errorf(codes.Internal, "build request: %v", err)
	}
	req.Header.Set("Content-Type", "application/json")
	req.Header.Set("Accept", "application/json")
	req.Header.Set("Authorization", "Bearer "+bearer)

	resp, err := c.http.Do(req)
	if err != nil {
		return nil, 0, retryableError{err}
	}
	defer resp.Body.Close()
	payload, err := io.ReadAll(io.LimitReader(resp.Body, maxResponseBytes))
	if err != nil {
		return nil, 0, retryableError{fmt.Errorf("read response: %w", err)}
	}
	if resp.StatusCode != http.StatusOK {
		return nil, 0, statusError(resp.StatusCode, payload)
	}

	var sealed response
	if err := json.Unmarshal(payload, &sealed); err != nil {
		return nil, 0, status.Errorf(codes.Internal, "decode response: %v", err)
	}
	if sealed.KeyVersion <= 0 {
		return nil, 0, status.Errorf(codes.Internal, "key service returned invalid key_version %d", sealed.KeyVersion)
	}
	if version > 0 && sealed.KeyVersion != version {
		return nil, 0, status.Errorf(codes.Internal, "key service returned key_version %d, requested %d", sealed.KeyVersion, version)
	}
	key, err := open(private, decapsulationKey, c.serverPublic, volumeID, sealed)
	if err != nil {
		return nil, 0, status.Errorf(codes.Internal, "open volume key: %v", err)
	}
	c.logger.Debug("fetched volume key", "volume_id", volumeID, "key_version", sealed.KeyVersion, "transport", transportName(hybrid))
	return key, sealed.KeyVersion, nil
}

func encodeOptional(raw []byte) string {
	if raw == nil {
		return ""
	}
	return base64.StdEncoding.EncodeToString(raw)
}

func transportName(hybrid bool) Transport {
	if hybrid {
		return TransportV3
	}
	return TransportV2
}

func statusError(code int, payload []byte) error {
	var body struct {
		Error string `json:"error"`
	}
	message := http.StatusText(code)
	if json.Unmarshal(payload, &body) == nil && body.Error != "" {
		message = body.Error
	}
	err := fmt.Errorf("key service returned %d: %s", code, message)
	switch {
	case code >= 500:
		return retryableError{err}
	case code == http.StatusUnauthorized:
		return unauthorizedError{err}
	case code == http.StatusForbidden:
		return status.Error(codes.PermissionDenied, err.Error())
	case code == http.StatusNotFound:
		return status.Error(codes.NotFound, err.Error())
	default:
		return status.Error(codes.Internal, err.Error())
	}
}

// open opens a v3 response when decapsulationKey is set and a v2 one when it
// is nil.
func open(private *ecdh.PrivateKey, decapsulationKey *mlkem.DecapsulationKey768, serverStatic *ecdh.PublicKey, volumeID string, sealed response) ([]byte, error) {
	var mlkemShared, mlkemCiphertext []byte
	if decapsulationKey != nil {
		// A v3 request answered without an ML-KEM ciphertext is refused
		// rather than opened with the classical derivation.
		if sealed.MLKEMCiphertext == "" {
			return nil, errors.New("response has no mlkem_ciphertext; the key service did not use the hybrid transport")
		}
		var err error
		if mlkemCiphertext, err = base64.StdEncoding.DecodeString(sealed.MLKEMCiphertext); err != nil {
			return nil, fmt.Errorf("mlkem_ciphertext: %w", err)
		}
		if mlkemShared, err = decapsulationKey.Decapsulate(mlkemCiphertext); err != nil {
			return nil, fmt.Errorf("mlkem_ciphertext: %w", err)
		}
		defer clear(mlkemShared)
	}
	ephemeralBytes, err := base64.StdEncoding.DecodeString(sealed.EphemeralPublicKey)
	if err != nil {
		return nil, fmt.Errorf("ephemeral_public_key: %w", err)
	}
	nonce, err := base64.StdEncoding.DecodeString(sealed.Nonce)
	if err != nil {
		return nil, fmt.Errorf("nonce: %w", err)
	}
	ciphertext, err := base64.StdEncoding.DecodeString(sealed.Ciphertext)
	if err != nil {
		return nil, fmt.Errorf("ciphertext: %w", err)
	}
	ephemeral, err := ecdh.X25519().NewPublicKey(ephemeralBytes)
	if err != nil {
		return nil, fmt.Errorf("ephemeral_public_key: %w", err)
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
		return nil, fmt.Errorf("nonce is %d bytes, want %d", len(nonce), gcm.NonceSize())
	}
	key, err := gcm.Open(nil, nonce, ciphertext, AAD(volumeID, sealed.KeyVersion))
	if err != nil {
		return nil, err
	}
	if len(key) != KeySize {
		clear(key)
		return nil, fmt.Errorf("volume key is %d bytes, want %d", len(key), KeySize)
	}
	return key, nil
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
// info = "kura-volume-key-transport/v3"). It stays secret while either
// ML-KEM-768 or X25519 holds.
func SealingKey(s Secrets) ([]byte, error) {
	ikm := concat(s.MLKEMShared, s.EphemeralShared, s.StaticShared)
	defer clear(ikm)
	salt := concat(s.ServerEphemeral, s.ClientPublic, s.ServerStatic, s.MLKEMPublic, s.MLKEMCiphertext)
	return hkdf.Key(sha256.New, ikm, salt, TransportInfo, 32)
}

// ClassicalSealingKey is the v2 key: HKDF-SHA256(ikm = X25519(ephemeral) ||
// X25519(static), salt = server ephemeral public || client public || server
// static public, info = "kura-volume-key-transport/v2").
func ClassicalSealingKey(ephemeralShared, staticShared, serverEphemeral, clientPublic, serverStatic []byte) ([]byte, error) {
	ikm := concat(ephemeralShared, staticShared)
	defer clear(ikm)
	return hkdf.Key(sha256.New, ikm, concat(serverEphemeral, clientPublic, serverStatic), ClassicalTransportInfo, 32)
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

// AAD authenticates the volume and the key version the passphrase belongs to.
func AAD(volumeID string, keyVersion int) []byte {
	return []byte(volumeID + "\x00" + strconv.Itoa(keyVersion))
}
