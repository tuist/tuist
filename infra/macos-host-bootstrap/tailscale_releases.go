package bootstrap

import (
	"errors"
	"fmt"
	"io/fs"
	"os"
	"path/filepath"
	"regexp"
)

// TailscaleReleaseFile is the name of a release's tarball inside its version
// directory, as the operator image lays them out:
// <dir>/<version>/tailscale-darwin-arm64.tar.gz.
const TailscaleReleaseFile = "tailscale-darwin-arm64.tar.gz"

var tailscaleVersionPattern = regexp.MustCompile(`^[0-9]+\.[0-9]+\.[0-9]+$`)

// LoadTailscaleReleases reads every Tailscale release under dir, keyed by
// version. A missing dir is no releases, which is what an operator image from
// before the per-version layout carries. A directory whose name is not a
// version is an error rather than skipped, so a mislabelled release cannot
// silently go missing from the image.
func LoadTailscaleReleases(dir string) (map[string][]byte, error) {
	entries, err := os.ReadDir(dir)
	if errors.Is(err, fs.ErrNotExist) {
		return map[string][]byte{}, nil
	}
	if err != nil {
		return nil, err
	}
	releases := map[string][]byte{}
	for _, entry := range entries {
		if !entry.IsDir() {
			continue
		}
		path := filepath.Join(dir, entry.Name(), TailscaleReleaseFile)
		if !tailscaleVersionPattern.MatchString(entry.Name()) {
			return nil, fmt.Errorf("%s is not a Tailscale version", filepath.Join(dir, entry.Name()))
		}
		tarball, err := os.ReadFile(path)
		if err != nil {
			return nil, err
		}
		if len(tarball) == 0 {
			return nil, fmt.Errorf("%s is empty", path)
		}
		releases[entry.Name()] = tarball
	}
	return releases, nil
}
