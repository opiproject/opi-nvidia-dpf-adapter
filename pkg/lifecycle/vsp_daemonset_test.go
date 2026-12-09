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

package lifecycle

import (
	"context"
	"encoding/json"
	"os"
	"path/filepath"
	"runtime"
	"slices"
	"strings"
	"testing"

	jsonpatch "github.com/evanphx/json-patch/v5"
	appsv1 "k8s.io/api/apps/v1"
	corev1 "k8s.io/api/core/v1"
	"k8s.io/apimachinery/pkg/api/equality"
	"k8s.io/apimachinery/pkg/apis/meta/v1/unstructured"
	apiruntime "k8s.io/apimachinery/pkg/runtime"
	"k8s.io/apimachinery/pkg/types"
	"sigs.k8s.io/controller-runtime/pkg/client"
	"sigs.k8s.io/controller-runtime/pkg/client/fake"
	"sigs.k8s.io/yaml"
)

// readLifecycleRepoFile reads a path relative to the adapter root.
func readLifecycleRepoFile(t *testing.T, parts ...string) []byte {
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

func labParams() VSPDaemonSetParams {
	return VSPDaemonSetParams{
		Namespace:       "opi-nvidia-dpf-adapter-system",
		Image:           "example.com/vsp:test",
		ImagePullPolicy: corev1.PullAlways,
		HostNetwork:     true,
		HealthPort:      18082,
		PCIVendor:       "nvidia",
		Flavor:          "dpf-lab-ovs-flavor",
		NodeSelector:    map[string]string{"hardware.opiproject.org/profile": "nvidia-bluefield"},
	}
}

// TestHardwareVSPDaemonSetMatchesLabOverlay renders the hardware overlay the way
// kustomize does (base DaemonSet plus pci-patch.yaml as a JSON patch) and
// requires the manager's rendering to match it, field for field.
func TestHardwareVSPDaemonSetMatchesLabOverlay(t *testing.T) {
	baseJSON, err := yaml.YAMLToJSON(readLifecycleRepoFile(t, "config", "vsp", "daemonset.yaml"))
	if err != nil {
		t.Fatal(err)
	}
	patchJSON, err := yaml.YAMLToJSON(readLifecycleRepoFile(t, "config", "overlays", "hardware", "pci-patch.yaml"))
	if err != nil {
		t.Fatal(err)
	}
	patch, err := jsonpatch.DecodePatch(patchJSON)
	if err != nil {
		t.Fatal(err)
	}
	overlayJSON, err := patch.Apply(baseJSON)
	if err != nil {
		t.Fatal(err)
	}
	var want appsv1.DaemonSet
	if err := json.Unmarshal(overlayJSON, &want); err != nil {
		t.Fatal(err)
	}

	// The image is pinned per deploy. The BFB URL is the release pin.
	p := labParams()
	p.Image = "example.com/vsp:test"
	p.BFBURL = DefaultBFBURL
	gotURL := ""
	for _, e := range want.Spec.Template.Spec.Containers[0].Env {
		if e.Name == "DPU_BFB_URL" {
			gotURL = e.Value
		}
	}
	if gotURL != DefaultBFBURL {
		t.Fatalf("lab pci-patch DPU_BFB_URL = %q, want the pinned bundle", gotURL)
	}
	want.Spec.Template.Spec.Containers[0].Image = p.Image
	// kustomize namePrefix rewrites the SA; the manager embeds the prefixed name.
	want.Spec.Template.Spec.ServiceAccountName = VSPServiceAccount

	got := HardwareVSPDaemonSet(p)
	if !equality.Semantic.DeepEqual(want.Spec.Template.Spec, got.Spec.Template.Spec) {
		t.Errorf("pod spec differs from hardware overlay:\nwant %+v\ngot  %+v",
			want.Spec.Template.Spec, got.Spec.Template.Spec)
	}
	if !equality.Semantic.DeepEqual(want.Spec.Selector, got.Spec.Selector) {
		t.Errorf("selector differs: want %v got %v", want.Spec.Selector, got.Spec.Selector)
	}
	if !equality.Semantic.DeepEqual(want.Spec.Template.Labels, got.Spec.Template.Labels) {
		t.Errorf("pod labels differ: want %v got %v", want.Spec.Template.Labels, got.Spec.Template.Labels)
	}
}

func TestHardwareVSPDaemonSetDefaultsHealthPort(t *testing.T) {
	ds := HardwareVSPDaemonSet(VSPDaemonSetParams{Namespace: "ns"})
	if !slices.Contains(ds.Spec.Template.Spec.Containers[0].Args, "--health-probe-bind-address=:18082") {
		t.Fatalf("health probe must default to :18082, args=%v", ds.Spec.Template.Spec.Containers[0].Args)
	}
	if ds.Spec.Template.Spec.Containers[0].ImagePullPolicy != corev1.PullIfNotPresent {
		t.Fatalf("pull policy default = %q", ds.Spec.Template.Spec.Containers[0].ImagePullPolicy)
	}
}

func vspTestScheme(t *testing.T) *apiruntime.Scheme {
	t.Helper()
	s := apiruntime.NewScheme()
	if err := appsv1.AddToScheme(s); err != nil {
		t.Fatal(err)
	}
	if err := corev1.AddToScheme(s); err != nil {
		t.Fatal(err)
	}
	return s
}

func dpuOperatorConfigOwner() *unstructured.Unstructured {
	owner := &unstructured.Unstructured{}
	owner.SetGroupVersionKind(DpuOperatorConfigGVK)
	owner.SetName("default")
	owner.SetUID(types.UID("uid-owner-1"))
	return owner
}

func getVSPDaemonSet(t *testing.T, cl client.Client, ns string) *appsv1.DaemonSet {
	t.Helper()
	ds := &appsv1.DaemonSet{}
	if err := cl.Get(context.Background(), types.NamespacedName{Namespace: ns, Name: VSPDaemonSetName}, ds); err != nil {
		t.Fatal(err)
	}
	return ds
}

func TestEnsureVSPDaemonSetCreatesOwnedDaemonSet(t *testing.T) {
	cl := fake.NewClientBuilder().WithScheme(vspTestScheme(t)).Build()
	p := labParams()
	if err := EnsureVSPDaemonSet(context.Background(), cl, dpuOperatorConfigOwner(), p); err != nil {
		t.Fatal(err)
	}
	ds := getVSPDaemonSet(t, cl, p.Namespace)
	if len(ds.OwnerReferences) != 1 || ds.OwnerReferences[0].Kind != "DpuOperatorConfig" ||
		ds.OwnerReferences[0].Name != "default" {
		t.Fatalf("owner references = %+v, want DpuOperatorConfig/default", ds.OwnerReferences)
	}
	if ds.Annotations[VSPSpecHashAnnotation] == "" {
		t.Fatal("spec hash annotation missing")
	}
}

func TestEnsureVSPDaemonSetIsNoOpWhenUnchanged(t *testing.T) {
	cl := fake.NewClientBuilder().WithScheme(vspTestScheme(t)).Build()
	p := labParams()
	owner := dpuOperatorConfigOwner()
	if err := EnsureVSPDaemonSet(context.Background(), cl, owner, p); err != nil {
		t.Fatal(err)
	}
	before := getVSPDaemonSet(t, cl, p.Namespace).ResourceVersion
	if err := EnsureVSPDaemonSet(context.Background(), cl, owner, p); err != nil {
		t.Fatal(err)
	}
	if after := getVSPDaemonSet(t, cl, p.Namespace).ResourceVersion; after != before {
		t.Fatalf("unchanged spec rewrote the DaemonSet: resourceVersion %s -> %s", before, after)
	}
}

func TestEnsureVSPDaemonSetUpdatesDriftedFlavor(t *testing.T) {
	cl := fake.NewClientBuilder().WithScheme(vspTestScheme(t)).Build()
	p := labParams()
	owner := dpuOperatorConfigOwner()
	if err := EnsureVSPDaemonSet(context.Background(), cl, owner, p); err != nil {
		t.Fatal(err)
	}
	p.Flavor = "other-flavor"
	if err := EnsureVSPDaemonSet(context.Background(), cl, owner, p); err != nil {
		t.Fatal(err)
	}
	args := getVSPDaemonSet(t, cl, p.Namespace).Spec.Template.Spec.Containers[0].Args
	if !slices.Contains(args, "--flavor=other-flavor") {
		t.Fatalf("flavor drift not corrected, args=%v", args)
	}
}

// An object the hardware overlay created has no owner. The first manager reconcile
// adopts it, so deleting the DpuOperatorConfig removes the DaemonSet.
func TestEnsureVSPDaemonSetAdoptsUnownedDaemonSet(t *testing.T) {
	p := labParams()
	existing := HardwareVSPDaemonSet(p)
	existing.Namespace = p.Namespace
	existing.Spec.Template.Spec.Containers[0].Args = []string{"--pci"}
	cl := fake.NewClientBuilder().WithScheme(vspTestScheme(t)).WithObjects(existing).Build()
	if err := EnsureVSPDaemonSet(context.Background(), cl, dpuOperatorConfigOwner(), p); err != nil {
		t.Fatal(err)
	}
	ds := getVSPDaemonSet(t, cl, p.Namespace)
	if len(ds.OwnerReferences) != 1 {
		t.Fatalf("unowned DaemonSet not adopted: owners=%+v", ds.OwnerReferences)
	}
	if !slices.Contains(ds.Spec.Template.Spec.Containers[0].Args, "--flavor=dpf-lab-ovs-flavor") {
		t.Fatalf("adopted DaemonSet kept old args: %v", ds.Spec.Template.Spec.Containers[0].Args)
	}
}

// Lab deploy must not apply a VSP DaemonSet of its own, and the manager
// patch must turn ownership on with the lab flavor.
func TestLabOverlayLeavesVSPToTheManager(t *testing.T) {
	kust := string(readLifecycleRepoFile(t, "config", "overlays", "hardware", "kustomization.yaml"))
	if strings.Contains(kust, "path: pci-patch.yaml") {
		t.Fatal("hardware overlay applies pci-patch.yaml; that DaemonSet would fight the manager")
	}
	del := string(readLifecycleRepoFile(t, "config", "overlays", "hardware", "delete-vsp-daemonset.yaml"))
	if !strings.Contains(del, "$patch: delete") || !strings.Contains(del, "kind: DaemonSet") {
		t.Fatal("hardware overlay must delete the kustomize VSP DaemonSet")
	}
	patch := string(readLifecycleRepoFile(t, "config", "overlays", "hardware", "manager-pull-always-patch.yaml"))
	for _, want := range []string{
		"--manage-vsp-daemonset",
		"--vsp-flavor=dpf-lab-ovs-flavor",
		"--vsp-image-pull-policy=Always",
		"VSP_IMAGE",
		"POD_NAMESPACE",
	} {
		if !strings.Contains(patch, want) {
			t.Errorf("manager patch missing %s", want)
		}
	}
	if strings.Contains(patch, "value: --vsp-bfb-url") {
		t.Fatal("hardware overlay sets --vsp-bfb-url; the pinned bundle is the default")
	}
	if !strings.Contains(kust, "env.[name=VSP_IMAGE].value") {
		t.Fatal("hardware overlay must copy the manager image into VSP_IMAGE")
	}
}
