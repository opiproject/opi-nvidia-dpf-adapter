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

package nodelabel

import (
	"context"
	"os"
	"path/filepath"
	"runtime"
	"strings"
	"testing"

	corev1 "k8s.io/api/core/v1"
	metav1 "k8s.io/apimachinery/pkg/apis/meta/v1"
	apiruntime "k8s.io/apimachinery/pkg/runtime"
	ctrl "sigs.k8s.io/controller-runtime"
	"sigs.k8s.io/controller-runtime/pkg/client"
	"sigs.k8s.io/controller-runtime/pkg/client/fake"
	"sigs.k8s.io/yaml"
)

func labelerScheme(t *testing.T) *apiruntime.Scheme {
	t.Helper()
	s := apiruntime.NewScheme()
	if err := corev1.AddToScheme(s); err != nil {
		t.Fatal(err)
	}
	return s
}

func node(name string, labels map[string]string) *corev1.Node {
	return &corev1.Node{ObjectMeta: metav1.ObjectMeta{Name: name, Labels: labels}}
}

func reconcileNode(t *testing.T, cl client.Client, name string) {
	t.Helper()
	r := &DpuLabeler{Client: cl}
	if _, err := r.Reconcile(context.Background(), ctrl.Request{
		NamespacedName: client.ObjectKey{Name: name},
	}); err != nil {
		t.Fatal(err)
	}
}

func getLabels(t *testing.T, cl client.Client, name string) map[string]string {
	t.Helper()
	n := &corev1.Node{}
	if err := cl.Get(context.Background(), client.ObjectKey{Name: name}, n); err != nil {
		t.Fatal(err)
	}
	return n.Labels
}

func TestNFDDpuLabelAddsBareDpuLabel(t *testing.T) {
	cl := fake.NewClientBuilder().WithScheme(labelerScheme(t)).WithObjects(
		node("bf3", map[string]string{NFDDpuFeatureLabel: "true"}),
	).Build()
	reconcileNode(t, cl, "bf3")
	if got := getLabels(t, cl, "bf3")[DpuLabel]; got != "true" {
		t.Fatalf("dpu label = %q, want true", got)
	}
}

func TestNoNFDLabelLeavesNodeAlone(t *testing.T) {
	cl := fake.NewClientBuilder().WithScheme(labelerScheme(t)).WithObjects(
		node("plain", map[string]string{"kubernetes.io/hostname": "plain"}),
		node("connectx", map[string]string{NFDDpuFeatureLabel: "false"}),
	).Build()
	reconcileNode(t, cl, "plain")
	reconcileNode(t, cl, "connectx")
	for _, name := range []string{"plain", "connectx"} {
		if _, ok := getLabels(t, cl, name)[DpuLabel]; ok {
			t.Fatalf("%s got dpu label without a true NFD DPU label", name)
		}
	}
}

func TestDpuLabelPersistsAfterNFDLabelRemoved(t *testing.T) {
	cl := fake.NewClientBuilder().WithScheme(labelerScheme(t)).WithObjects(
		node("enrolled", map[string]string{DpuLabel: "true"}),
	).Build()
	reconcileNode(t, cl, "enrolled")
	if got := getLabels(t, cl, "enrolled")[DpuLabel]; got != "true" {
		t.Fatalf("enrolled host lost dpu label after the card went away: %q", got)
	}
}

func TestReconcileIsIdempotent(t *testing.T) {
	cl := fake.NewClientBuilder().WithScheme(labelerScheme(t)).WithObjects(
		node("bf3", map[string]string{NFDDpuFeatureLabel: "true", DpuLabel: "true"}),
	).Build()
	before := getLabels(t, cl, "bf3")
	reconcileNode(t, cl, "bf3")
	after := getLabels(t, cl, "bf3")
	if len(before) != len(after) || after[DpuLabel] != "true" {
		t.Fatalf("labels changed on a node already labeled: before=%v after=%v", before, after)
	}
}

// The flash-trigger rule must match BlueField-3 functions only. A rule that
// matches all of vendor 15b3 would flash ConnectX NICs.
func TestFlashTriggerRuleMatchesOnlyBlueField3(t *testing.T) {
	for _, path := range [][]string{
		{"config", "samples", "nodefeaturerule-bluefield-dpu.yaml"},
		{"config", "overlays", "hardware", "nodefeaturerule-bluefield-dpu.yaml"},
	} {
		t.Run(filepath.Join(path...), func(t *testing.T) {
			checkFlashTriggerRule(t, readNodeLabelRepoFile(t, path...))
		})
	}
}

// A2: the hardware overlay must ship the dpu feature rule, so a vendor=nvidia
// install needs no separate apply.
func TestLabOverlayShipsFlashTriggerRule(t *testing.T) {
	kust := string(readNodeLabelRepoFile(t, "config", "overlays", "hardware", "kustomization.yaml"))
	if !strings.Contains(kust, "nodefeaturerule-bluefield-dpu.yaml") {
		t.Fatal("hardware overlay does not include nodefeaturerule-bluefield-dpu.yaml")
	}
}

func checkFlashTriggerRule(t *testing.T, raw []byte) {
	t.Helper()
	var rule struct {
		Spec struct {
			Rules []struct {
				Labels        map[string]string `json:"labels"`
				MatchFeatures []struct {
					Feature          string `json:"feature"`
					MatchExpressions map[string]struct {
						Op    string   `json:"op"`
						Value []string `json:"value"`
					} `json:"matchExpressions"`
				} `json:"matchFeatures"`
			} `json:"rules"`
		} `json:"spec"`
	}
	if err := yaml.Unmarshal(raw, &rule); err != nil {
		t.Fatal(err)
	}
	if len(rule.Spec.Rules) != 1 {
		t.Fatalf("rules = %d, want 1", len(rule.Spec.Rules))
	}
	r := rule.Spec.Rules[0]
	if r.Labels["dpu"] != "true" {
		t.Fatalf("rule labels = %v, want dpu=true", r.Labels)
	}
	if len(r.MatchFeatures) != 1 {
		t.Fatalf("matchFeatures = %d, want 1", len(r.MatchFeatures))
	}
	devices := r.MatchFeatures[0].MatchExpressions["device"].Value
	want := []string{"a2dc", "a2dd"}
	if len(devices) != len(want) || devices[0] != want[0] || devices[1] != want[1] {
		t.Fatalf("device match = %v, want %v (BlueField-3 only)", devices, want)
	}
}

func readNodeLabelRepoFile(t *testing.T, parts ...string) []byte {
	t.Helper()
	_, file, _, ok := runtime.Caller(0)
	if !ok {
		t.Fatal("cannot locate test file")
	}
	b, err := os.ReadFile(filepath.Join(append([]string{filepath.Dir(file), "..", ".."}, parts...)...))
	if err != nil {
		t.Fatal(err)
	}
	return b
}

func TestMissingNodeIsIgnored(t *testing.T) {
	cl := fake.NewClientBuilder().WithScheme(labelerScheme(t)).Build()
	r := &DpuLabeler{Client: cl}
	if _, err := r.Reconcile(context.Background(), ctrl.Request{
		NamespacedName: client.ObjectKey{Name: "gone"},
	}); err != nil {
		t.Fatalf("missing node must not error: %v", err)
	}
}
