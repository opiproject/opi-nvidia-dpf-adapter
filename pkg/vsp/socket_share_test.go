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

package vsp

import (
	"os"
	"path/filepath"
	"runtime"
	"testing"

	appsv1 "k8s.io/api/apps/v1"
	corev1 "k8s.io/api/core/v1"
	"sigs.k8s.io/yaml"
)

// The official dpu-operator daemon (99.daemonset.yaml) mounts this hostPath
// Bidirectional. The upstream dpu-daemon dials the VSP socket through it.
const officialDaemonHostPath = "/var/run/dpu-daemon"

// A8: the VSP ships alone. The opi-daemon stand-in and its sidecar are gone,
// so the base DaemonSet must not carry a second container.
func TestDefaultVSPHasNoStandInContainer(t *testing.T) {
	ds := loadDaemonSet(t, "config", "vsp", "daemonset.yaml")
	containers := ds.Spec.Template.Spec.Containers
	if len(containers) != 1 || containers[0].Name != "vsp" {
		names := make([]string, 0, len(containers))
		for _, c := range containers {
			names = append(names, c.Name)
		}
		t.Fatalf("VSP DaemonSet containers = %v, want exactly [vsp]", names)
	}
}

func TestDefaultVSPEmptyDirIsNotTheIndependentDaemonPath(t *testing.T) {
	ds := loadDaemonSet(t, "config", "vsp", "daemonset.yaml")
	for _, v := range ds.Spec.Template.Spec.Volumes {
		if v.HostPath != nil {
			t.Fatalf("default VSP volume %q is hostPath; kind cannot share that with Restricted PSS", v.Name)
		}
	}
}

func TestHardwareOverlaySharesOfficialHostPath(t *testing.T) {
	b := readRepoFile(t, "config", "overlays", "hardware-vsp", "pci-patch.yaml")
	var patches []map[string]any
	if err := yaml.Unmarshal(b, &patches); err != nil {
		t.Fatal(err)
	}
	var vols []corev1.Volume
	for _, p := range patches {
		if p["path"] != "/spec/template/spec/volumes" {
			continue
		}
		raw, err := yaml.Marshal(p["value"])
		if err != nil {
			t.Fatal(err)
		}
		if err := yaml.Unmarshal(raw, &vols); err != nil {
			t.Fatal(err)
		}
	}
	found := false
	for _, v := range vols {
		if v.HostPath != nil && v.HostPath.Path == officialDaemonHostPath {
			found = true
			if v.HostPath.Type == nil || *v.HostPath.Type != corev1.HostPathDirectoryOrCreate {
				t.Errorf("hostPath %s type = %v, want DirectoryOrCreate", officialDaemonHostPath, v.HostPath.Type)
			}
		}
	}
	if !found {
		t.Fatalf("hardware overlay volumes missing hostPath %s: %+v", officialDaemonHostPath, vols)
	}
}

func TestSocketDirModeIsNotWorldWritable(t *testing.T) {
	if SocketDirPerm&0o022 != 0 {
		t.Fatalf("SocketDirPerm=%#o is world/group writable; official PathManager wants root-only", SocketDirPerm)
	}
}

func loadDaemonSet(t *testing.T, parts ...string) *appsv1.DaemonSet {
	t.Helper()
	b := readRepoFile(t, parts...)
	var ds appsv1.DaemonSet
	if err := yaml.Unmarshal(b, &ds); err != nil {
		t.Fatal(err)
	}
	if ds.Kind != "DaemonSet" {
		t.Fatalf("%s kind = %q, want DaemonSet", filepath.Join(parts...), ds.Kind)
	}
	return &ds
}

func readRepoFile(t *testing.T, parts ...string) []byte {
	t.Helper()
	var candidates []string
	if wd, err := os.Getwd(); err == nil {
		for d := wd; ; d = filepath.Dir(d) {
			candidates = append(candidates, filepath.Join(append([]string{d}, parts...)...))
			if d == filepath.Dir(d) {
				break
			}
		}
	}
	if _, file, _, ok := runtime.Caller(0); ok {
		candidates = append(candidates, filepath.Join(append([]string{filepath.Dir(file), "..", ".."}, parts...)...))
	}
	var last error
	for _, path := range candidates {
		b, err := os.ReadFile(path)
		if err == nil {
			return b
		}
		last = err
	}
	t.Fatalf("read %s: %v", filepath.Join(parts...), last)
	return nil
}
