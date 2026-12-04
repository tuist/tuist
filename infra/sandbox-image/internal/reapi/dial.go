package reapi

import (
	"crypto/tls"
	"fmt"
	"strings"
	"time"

	"google.golang.org/grpc"
	"google.golang.org/grpc/credentials"
	"google.golang.org/grpc/credentials/insecure"
	"google.golang.org/grpc/keepalive"
)

// Dial opens a lazy connection to a grpc:// or grpcs:// cache endpoint.
// Credentials are per-RPC metadata, never part of the connection.
func Dial(endpoint string) (*grpc.ClientConn, error) {
	if len(endpoint) > 4096 {
		return nil, fmt.Errorf("invalid CAS endpoint")
	}
	var transport credentials.TransportCredentials
	switch {
	case strings.HasPrefix(endpoint, "grpcs://"):
		transport = credentials.NewTLS(&tls.Config{MinVersion: tls.VersionTLS12})
		endpoint = strings.TrimPrefix(endpoint, "grpcs://")
	case strings.HasPrefix(endpoint, "grpc://"):
		transport = insecure.NewCredentials()
		endpoint = strings.TrimPrefix(endpoint, "grpc://")
	default:
		return nil, fmt.Errorf("invalid CAS endpoint scheme")
	}
	return grpc.NewClient(endpoint, grpc.WithTransportCredentials(transport), grpc.WithDefaultCallOptions(grpc.MaxCallRecvMsgSize(MaxMetadata)), grpc.WithKeepaliveParams(keepaliveParams))
}

// keepaliveParams ping the CAS connection while reads run on it, like the
// node blob cache's (sandboxd's blobcache): a connection that died silently
// fails its reads within seconds, so Bazel retries the action, instead of
// hanging the action until its session deadline.
var keepaliveParams = keepalive.ClientParameters{Time: 15 * time.Second, Timeout: 10 * time.Second}
