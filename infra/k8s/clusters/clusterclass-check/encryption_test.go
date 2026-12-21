package main

import (
	"encoding/json"
	"os"
	"path/filepath"
	"strings"
	"testing"

	"sigs.k8s.io/yaml"
)

func loadClusterClass(t *testing.T) (clusterClass, []byte, map[string]any) {
	t.Helper()
	raw, err := os.ReadFile("../clusterclass-tuist.yaml")
	if err != nil {
		t.Fatal(err)
	}
	var cc clusterClass
	var base []byte
	for _, doc := range strings.Split(string(raw), "\n---\n") {
		var meta struct{ Kind string }
		if err := yaml.Unmarshal([]byte(doc), &meta); err != nil {
			t.Fatal(err)
		}
		switch meta.Kind {
		case "ClusterClass":
			if err := yaml.Unmarshal([]byte(doc), &cc); err != nil {
				t.Fatal(err)
			}
		case "KubeadmControlPlaneTemplate":
			if base, err = yaml.YAMLToJSON([]byte(doc)); err != nil {
				t.Fatal(err)
			}
		}
	}
	vars := map[string]any{}
	for _, v := range cc.Spec.Variables {
		if d := v.Schema.OpenAPIV3Schema.Default; d != nil {
			vars[v.Name] = d
		}
	}
	return cc, base, vars
}

type renderedSpec struct {
	Spec struct {
		Template struct {
			Spec struct {
				KubeadmConfigSpec struct {
					ClusterConfiguration struct {
						EncryptionAlgorithm string `json:"encryptionAlgorithm"`
						APIServer           struct {
							ExtraArgs []struct{ Name, Value string } `json:"extraArgs"`
						} `json:"apiServer"`
					} `json:"clusterConfiguration"`
					Files []struct {
						Path        string `json:"path"`
						Content     string `json:"content"`
						ContentFrom struct {
							Secret struct{ Name, Key string } `json:"secret"`
						} `json:"contentFrom"`
					} `json:"files"`
					PreKubeadmCommands []string `json:"preKubeadmCommands"`
				} `json:"kubeadmConfigSpec"`
			} `json:"spec"`
		} `json:"template"`
	} `json:"spec"`
}

func renderWith(t *testing.T, set map[string]any) renderedSpec {
	t.Helper()
	cc, base, vars := loadClusterClass(t)
	for k, v := range set {
		vars[k] = v
	}
	doc, _, err := render(cc, base, vars)
	if err != nil {
		t.Fatal(err)
	}
	var r renderedSpec
	if err := json.Unmarshal(doc, &r); err != nil {
		t.Fatal(err)
	}
	return r
}

// The first provider writes and every listed one reads: secretbox writes, and
// identity stays listed so a step back to identity-first reads everything.
// A Cluster without the variable renders no encryption at all.
func TestEtcdEncryptionProviderOrder(t *testing.T) {
	for _, tc := range []struct {
		value     any
		providers []string // nil: no EncryptionConfiguration at all
	}{
		{value: nil},
		{value: "secretbox-first", providers: []string{"secretbox", "identity"}},
	} {
		set := map[string]any{}
		if tc.value != nil {
			set["etcdEncryptionAtRest"] = tc.value
		}
		r := renderWith(t, set)
		s := r.Spec.Template.Spec.KubeadmConfigSpec

		var arg string
		for _, a := range s.ClusterConfiguration.APIServer.ExtraArgs {
			if a.Name == "encryption-provider-config" {
				arg = a.Value
			}
		}
		files := map[string]int{}
		for i, f := range s.Files {
			files[f.Path] = i
		}
		renders := false
		for _, c := range s.PreKubeadmCommands {
			renders = renders || c == "/usr/local/sbin/tuist-etcd-encryption-config"
		}

		if tc.providers == nil {
			if arg != "" || renders {
				t.Errorf("%v: renders encryption (arg %q, command %v), want nothing", tc.value, arg, renders)
			}
			for p := range files {
				if strings.HasPrefix(p, "/etc/kubernetes/encryption/") {
					t.Errorf("%v: writes %s, want nothing", tc.value, p)
				}
			}
			continue
		}

		if arg != "/etc/kubernetes/encryption/config.yaml" || !renders {
			t.Errorf("%v: arg %q, render command %v", tc.value, arg, renders)
		}
		key, ok := files["/etc/kubernetes/encryption/key"]
		if !ok || s.Files[key].ContentFrom.Secret.Name != "clusterclass-check-etcd-encryption" || s.Files[key].ContentFrom.Secret.Key != "key" {
			t.Errorf("%v: key file must come from <cluster>-etcd-encryption/key", tc.value)
		}
		tpl, ok := files["/etc/kubernetes/encryption/config.template.yaml"]
		if !ok {
			t.Fatalf("%v: no config template", tc.value)
		}
		var config struct {
			Kind      string
			Resources []struct {
				Resources []string
				Providers []map[string]struct {
					Keys []struct{ Name, Secret string }
				}
			}
		}
		if err := yaml.Unmarshal([]byte(s.Files[tpl].Content), &config); err != nil {
			t.Fatalf("%v: template is not YAML: %v", tc.value, err)
		}
		if config.Kind != "EncryptionConfiguration" || len(config.Resources) != 1 || strings.Join(config.Resources[0].Resources, ",") != "secrets" {
			t.Fatalf("%v: unexpected config %+v", tc.value, config)
		}
		var got []string
		for _, p := range config.Resources[0].Providers {
			for name, body := range p {
				got = append(got, name)
				if name == "secretbox" && (len(body.Keys) != 1 || body.Keys[0].Secret != "@SECRETBOX_KEY@") {
					t.Errorf("%v: secretbox keys %+v, want one placeholder key", tc.value, body.Keys)
				}
			}
		}
		if strings.Join(got, ",") != strings.Join(tc.providers, ",") {
			t.Errorf("%v: providers %v, want %v", tc.value, got, tc.providers)
		}
	}
}

func TestPKIEncryptionAlgorithm(t *testing.T) {
	if got := renderWith(t, nil).Spec.Template.Spec.KubeadmConfigSpec.ClusterConfiguration.EncryptionAlgorithm; got != "" {
		t.Errorf("unset renders %q, want nothing (Cluster API's RSA-2048)", got)
	}
	r := renderWith(t, map[string]any{"pkiEncryptionAlgorithm": "ECDSA-P256"})
	if got := r.Spec.Template.Spec.KubeadmConfigSpec.ClusterConfiguration.EncryptionAlgorithm; got != "ECDSA-P256" {
		t.Errorf("got %q, want ECDSA-P256", got)
	}
}

// A member rendered without the variable cannot read the cluster's encrypted
// Secrets, so every Cluster on this class declares it.
func TestEveryClusterDeclaresEtcdEncryption(t *testing.T) {
	paths, err := filepath.Glob("../workloads/*/cluster.yaml")
	if err != nil || len(paths) == 0 {
		t.Fatalf("no workload clusters: %v", err)
	}
	for _, p := range paths {
		raw, err := os.ReadFile(p)
		if err != nil {
			t.Fatal(err)
		}
		var c struct {
			Spec struct {
				Topology struct {
					ClassRef  struct{ Name string } `json:"classRef"`
					Variables []struct {
						Name  string
						Value any
					}
				}
			}
		}
		if err := yaml.Unmarshal(raw, &c); err != nil {
			t.Fatal(err)
		}
		if c.Spec.Topology.ClassRef.Name != "tuist-hcloud" {
			continue
		}
		found := false
		for _, v := range c.Spec.Topology.Variables {
			found = found || v.Name == "etcdEncryptionAtRest"
		}
		if !found {
			t.Errorf("%s does not declare etcdEncryptionAtRest; declare it as \"secretbox-first\" and never remove it", p)
		}
	}
}
