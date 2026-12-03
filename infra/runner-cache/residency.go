package cachevolumes

import (
	"os"
	"path/filepath"
	"strconv"
	"strings"
)

// MasterNodeLabelPrefix advertises one lineage with an installed master per
// Node label. The suffix is the first 48 characters of the lineage's scope,
// which the server derives from the volume and its generation.
const MasterNodeLabelPrefix = "tuist.dev/cache-volume-"

// MasterNodeLabels reports which lineages have a master on this host, and the
// newest generation of each as the label's value, read
// from the masters directory under root, so dispatch can prefer this host for
// jobs that attach them. A partial download or copy does not count.
func MasterNodeLabels(root string) (map[string]string, error) {
	labels := map[string]string{}
	scopes, err := os.ReadDir(filepath.Join(root, "masters"))
	if os.IsNotExist(err) {
		return labels, nil
	}
	if err != nil {
		return nil, err
	}
	for _, scope := range scopes {
		if !scope.IsDir() || !scopePattern.MatchString(scope.Name()) {
			continue
		}
		images, err := os.ReadDir(filepath.Join(root, "masters", scope.Name()))
		if err != nil {
			return nil, err
		}
		// The value is the newest generation installed, so dispatch can tell a
		// host holding the saved HEAD from one holding an older copy. `true`
		// (what hosts advertised before) stays for a master whose name carries
		// no generation.
		value := ""
		newest := int64(0)
		for _, image := range images {
			if !image.Type().IsRegular() || !strings.HasSuffix(image.Name(), ".img") {
				continue
			}
			value = "true"
			if generation, ok := masterGeneration(image.Name()); ok && generation > newest {
				newest = generation
			}
		}
		if newest > 0 {
			value = strconv.FormatInt(newest, 10)
		}
		if value != "" {
			labels[MasterNodeLabelPrefix+scope.Name()[:48]] = value
		}
	}
	return labels, nil
}
