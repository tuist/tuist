//go:build !linux && !darwin

package executor

import (
	"fmt"

	worker "github.com/tuist/tuist/infra/sandbox-image/internal/reapi"
)

func confine(*worker.Worker, request) (func() error, error) {
	return nil, fmt.Errorf("remote execution requires Linux or macOS")
}
