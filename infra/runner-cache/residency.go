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

// NodeLabels advertises one MasterNodeLabelPrefix label per checkout lineage
// with a master on this host, so dispatch can prefer this host for jobs that
// attach the checkout, as it does for custom volumes. Without them a
// repository whose jobs attach only a checkout was never steered to a host
// holding one: on 2026-12-16 a new account's checkouts started empty on 9 of
// 12 Linux and 13 of 16 macOS jobs. The value is `true`: the host keeps the
// master current from jobs' exports, so the HEAD generation it was restored
// from does not describe it.
func (c *Checkouts) NodeLabels() map[string]string {
	labels := map[string]string{}
	if c == nil {
		return labels
	}
	for _, master := range c.masters() {
		labels[MasterNodeLabelPrefix+master.scope[:48]] = "true"
	}
	return labels
}
