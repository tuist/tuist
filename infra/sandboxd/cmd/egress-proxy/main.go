// Command egress-proxy carries one restricted sandbox's web connections. The
// daemon starts it with its control socket as descriptor 3
// (internal/egressproxy).
package main

import (
	"log/slog"
	"os"

	"github.com/tuist/tuist/infra/sandboxd/internal/egressproxy"
)

func main() {
	logger := slog.New(slog.NewJSONHandler(os.Stderr, nil))
	if err := egressproxy.Main(logger); err != nil {
		logger.Error("serving the egress proxy", "error", err)
		os.Exit(1)
	}
}
