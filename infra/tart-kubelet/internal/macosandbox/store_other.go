//go:build !darwin

package macosandbox

import (
	"context"
	"errors"
)

// NewStoreVolumes has no volumes outside macOS, where no sandbox host runs.
func NewStoreVolumes() storeVolumes { return unsupportedVolumes{} }

type unsupportedVolumes struct{}

func (unsupportedVolumes) Mounted(context.Context, string) (bool, error) {
	return false, errors.ErrUnsupported
}
func (unsupportedVolumes) Device(context.Context) (string, error) { return "", errors.ErrUnsupported }
func (unsupportedVolumes) Create(context.Context, string, []byte) error {
	return errors.ErrUnsupported
}
func (unsupportedVolumes) Unlock(context.Context, string, string, []byte) error {
	return errors.ErrUnsupported
}
func (unsupportedVolumes) Delete(context.Context, string) error { return errors.ErrUnsupported }
