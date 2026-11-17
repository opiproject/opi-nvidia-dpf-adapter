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
	"strings"
	"testing"

	rbacv1 "k8s.io/api/rbac/v1"
	"sigs.k8s.io/yaml"
)

// vspClusterRole returns the nvidia-vsp-role ClusterRole from config/vsp/rbac.yaml.
func vspClusterRole(t *testing.T) rbacv1.ClusterRole {
	t.Helper()
	raw := strings.ReplaceAll(string(readRepoFile(t, "config", "vsp", "rbac.yaml")), "\r\n", "\n")
	for _, doc := range strings.Split(raw, "\n---\n") {
		var role rbacv1.ClusterRole
		if err := yaml.Unmarshal([]byte(doc), &role); err != nil {
			t.Fatal(err)
		}
		if role.Kind == "ClusterRole" && role.Name == "nvidia-vsp-role" {
			return role
		}
	}
	t.Fatal("nvidia-vsp-role ClusterRole not found in config/vsp/rbac.yaml")
	return rbacv1.ClusterRole{}
}

// A9: no wildcards, no status writes, and no whole-object updates.
func TestVSPRoleIsLeastPrivilege(t *testing.T) {
	role := vspClusterRole(t)
	for _, rule := range role.Rules {
		for _, res := range rule.Resources {
			if res == "*" || strings.Contains(res, "/status") {
				t.Errorf("VSP role grants %q; the VSP must not write status", res)
			}
		}
		for _, verb := range rule.Verbs {
			if verb == "*" {
				t.Errorf("VSP role uses wildcard verb on %v", rule.Resources)
			}
			if verb == "update" {
				t.Errorf("VSP role grants update on %v; use patch", rule.Resources)
			}
		}
	}
}

// B4 and A9: the VSP may create, patch, and delete only DPUServiceInterface.
func TestVSPRoleWritesOnlyDPUServiceInterfaces(t *testing.T) {
	role := vspClusterRole(t)
	writable := map[string][]string{}
	for _, rule := range role.Rules {
		for _, verb := range rule.Verbs {
			if verb == "create" || verb == "patch" || verb == "delete" {
				for _, res := range rule.Resources {
					writable[res] = append(writable[res], verb)
				}
			}
		}
	}
	if len(writable) != 2 {
		t.Fatalf("writable resources = %v, want dataprocessingunits (patch) and dpuserviceinterfaces", writable)
	}
	if got := writable["dataprocessingunits"]; len(got) != 1 || got[0] != "patch" {
		t.Errorf("dataprocessingunits writes = %v, want [patch]", got)
	}
	if got := writable["dpuserviceinterfaces"]; len(got) != 3 {
		t.Errorf("dpuserviceinterfaces writes = %v, want create, patch, delete", got)
	}
}
