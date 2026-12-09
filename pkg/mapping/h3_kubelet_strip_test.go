/*
Copyright 2026 Kartikey Gupta.

Licensed under the Apache License, Version 2.0 (the "License");
you may not use this file except in compliance with the License.
You may obtain a copy of the License at

    http://www.apache.org/licenses/LICENSE-2.0

Unless required by applicable law or agreed to in writing, software
distributed under the License is distributed on an "AS IS" BASIS,
WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
See the License for the specific language governing permissions and
limitations under the License.
*/

package mapping

import (
	"os"
	"path/filepath"
	"strings"
	"testing"

	"sigs.k8s.io/yaml"
)

// H3 markers that must appear in both the lab DPUFlavor sample and the
// FieldMapping configFiles stamp so greenfield Create strips Kamaji's
// 1.35-only kubelet fields on the BF without host SSH.
var h3Markers = []string{
	"/usr/local/sbin/opi-strip-kubelet-1.35.sh",
	"/etc/systemd/system/opi-strip-kubelet-1.35.timer",
	"crashLoopBackOff",
	"imagePullCredentialsVerificationPolicy",
}

func TestH3KubeletStripInLabFlavorAndMapping(t *testing.T) {
	root := repoRoot(t)
	lab := filepath.Join(root, "config", "samples", "dpuflavor-bf3-hardware.yaml")
	mapPath := filepath.Join(root, "config", "mappings", "dataprocessingunit.yaml")
	labBytes, err := os.ReadFile(lab)
	if err != nil {
		t.Fatal(err)
	}
	mapBytes, err := os.ReadFile(mapPath)
	if err != nil {
		t.Fatal(err)
	}
	for _, m := range h3Markers {
		if !strings.Contains(string(labBytes), m) {
			t.Errorf("lab flavor %s missing %q", lab, m)
		}
		if !strings.Contains(string(mapBytes), m) {
			t.Errorf("mapping %s missing %q", mapPath, m)
		}
	}

	// Lab sample must list the strip script as a configFiles path.
	var flavor struct {
		Spec struct {
			ConfigFiles []struct {
				Path string `json:"path"`
			} `json:"configFiles"`
		} `json:"spec"`
	}
	if err := yaml.Unmarshal(labBytes, &flavor); err != nil {
		t.Fatal(err)
	}
	found := false
	for _, cf := range flavor.Spec.ConfigFiles {
		if cf.Path == "/usr/local/sbin/opi-strip-kubelet-1.35.sh" {
			found = true
			break
		}
	}
	if !found {
		t.Fatal("dpuflavor-bf3-hardware.yaml configFiles missing opi-strip-kubelet-1.35.sh path")
	}
}
