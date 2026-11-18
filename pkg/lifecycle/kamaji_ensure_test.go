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
	"os"
	"path/filepath"
	"testing"

	corev1 "k8s.io/api/core/v1"
	storagev1 "k8s.io/api/storage/v1"
	metav1 "k8s.io/apimachinery/pkg/apis/meta/v1"
	apiruntime "k8s.io/apimachinery/pkg/runtime"
	"sigs.k8s.io/controller-runtime/pkg/client"
	"sigs.k8s.io/controller-runtime/pkg/client/fake"
	"sigs.k8s.io/yaml"
)

func kamajiTestScheme(t *testing.T) *apiruntime.Scheme {
	t.Helper()
	s := apiruntime.NewScheme()
	if err := corev1.AddToScheme(s); err != nil {
		t.Fatal(err)
	}
	if err := storagev1.AddToScheme(s); err != nil {
		t.Fatal(err)
	}
	return s
}

func kamajiParams() DPUClusterParams {
	return DPUClusterParams{
		Enabled:      true,
		Name:         "dpu-cluster-1",
		Namespace:    DefaultNamespace,
		VIP:          "172.22.1.200",
		Bridge:       "br-dpu",
		StorageClass: KamajiStorageClass,
	}
}

func withLocalPathSC() *storagev1.StorageClass {
	return &storagev1.StorageClass{
		ObjectMeta:  metav1.ObjectMeta{Name: KamajiStorageClass},
		Provisioner: "rancher.io/local-path",
	}
}

func withControlPlaneNode(name string) *corev1.Node {
	return &corev1.Node{
		ObjectMeta: metav1.ObjectMeta{
			Name:   name,
			Labels: map[string]string{controlPlaneLabel: "true"},
		},
	}
}

func TestValidateKamajiInstallConfigPinned(t *testing.T) {
	if err := ValidateKamajiInstallConfig(DefaultKamajiInstallConfig()); err != nil {
		t.Fatal(err)
	}
	bad := DefaultKamajiInstallConfig()
	bad.ChartVersion = "9.9.9"
	if err := ValidateKamajiInstallConfig(bad); err == nil {
		t.Fatal("expected pin rejection")
	}
}

func TestKamajiConfigMatchesVersionsYAML(t *testing.T) {
	b, err := os.ReadFile(filepath.Join("..", "..", "config", "versions.yaml"))
	if err != nil {
		t.Fatal(err)
	}
	var pin struct {
		Kamaji struct {
			Helm struct {
				Chart     string `json:"chart"`
				Repo      string `json:"repo"`
				Version   string `json:"version"`
				Release   string `json:"release"`
				Namespace string `json:"namespace"`
				Owner     string `json:"owner"`
			} `json:"helm"`
			Image struct {
				Repository string `json:"repository"`
				Tag        string `json:"tag"`
			} `json:"image"`
			StorageClass string `json:"storageClass"`
		} `json:"kamaji"`
	}
	if err := yaml.Unmarshal(b, &pin); err != nil {
		t.Fatal(err)
	}
	if pin.Kamaji.Helm.Chart != KamajiChartName || pin.Kamaji.Helm.Repo != KamajiChartRepo ||
		pin.Kamaji.Helm.Version != KamajiChartVersion || pin.Kamaji.Helm.Release != KamajiReleaseName ||
		pin.Kamaji.Helm.Namespace != KamajiNamespace || pin.Kamaji.Helm.Owner != ReleaseOwner ||
		pin.Kamaji.Image.Repository != KamajiImageRepo || pin.Kamaji.Image.Tag != KamajiImageTag ||
		pin.Kamaji.StorageClass != KamajiStorageClass {
		t.Fatalf("config/versions.yaml kamaji pin drifted: %+v", pin.Kamaji)
	}
}

func TestEnsureKamajiFreshInstall(t *testing.T) {
	cl := fake.NewClientBuilder().WithScheme(kamajiTestScheme(t)).
		WithObjects(withLocalPathSC(), withControlPlaneNode("n1")).Build()
	mem := &MemoryHelmClient{}
	r := &LifecycleManager{Client: cl, Helm: mem}
	rep, err := r.EnsureKamaji(context.Background(), kamajiParams())
	if err != nil {
		t.Fatal(err)
	}
	if rep.Phase != kamajiPhaseInstalling {
		t.Fatalf("phase=%s want %s", rep.Phase, kamajiPhaseInstalling)
	}
	got, err := mem.GetRelease(context.Background(), KamajiNamespace, KamajiReleaseName)
	if err != nil {
		t.Fatal(err)
	}
	if !got.ManagedByAdapter() || got.ChartVersion != KamajiChartVersion {
		t.Fatalf("release=%+v", got)
	}
}

func TestEnsureKamajiAlreadyPresentOwned(t *testing.T) {
	cl := fake.NewClientBuilder().WithScheme(kamajiTestScheme(t)).
		WithObjects(withLocalPathSC(), withControlPlaneNode("n1")).Build()
	cfg := DefaultKamajiInstallConfig()
	mem := &MemoryHelmClient{rels: map[string]HelmRelease{
		releaseKey(KamajiNamespace, KamajiReleaseName): OwnedRelease(cfg),
	}}
	r := &LifecycleManager{Client: cl, Helm: mem}
	rep, err := r.EnsureKamaji(context.Background(), kamajiParams())
	if err != nil {
		t.Fatal(err)
	}
	if rep.Phase != kamajiPhaseWaitingCluster {
		t.Fatalf("phase=%s want %s", rep.Phase, kamajiPhaseWaitingCluster)
	}
	if mem.Upgrades != 0 {
		t.Fatalf("upgrades=%d want 0 (no forced upgrade at pin)", mem.Upgrades)
	}
}

func TestEnsureKamajiMissingStorageClass(t *testing.T) {
	cl := fake.NewClientBuilder().WithScheme(kamajiTestScheme(t)).
		WithObjects(withControlPlaneNode("n1")).Build()
	r := &LifecycleManager{Client: cl, Helm: &MemoryHelmClient{}}
	rep, err := r.EnsureKamaji(context.Background(), kamajiParams())
	if err == nil {
		t.Fatal("expected StorageClass error")
	}
	if rep.Phase != kamajiPhaseBlocked {
		t.Fatalf("phase=%s want %s", rep.Phase, kamajiPhaseBlocked)
	}
}

func TestEnsureKamajiUnmanagedWithCRD(t *testing.T) {
	cl := fake.NewClientBuilder().WithScheme(kamajiTestScheme(t)).
		WithObjects(withLocalPathSC(), withControlPlaneNode("n1")).Build()
	mem := &MemoryHelmClient{rels: map[string]HelmRelease{
		releaseKey(KamajiNamespace, KamajiReleaseName): {
			Name: KamajiReleaseName, Namespace: KamajiNamespace,
			ChartVersion: KamajiChartVersion, Status: HelmStatusDeployed,
			Labels: map[string]string{"app": "foreign"},
		},
	}}
	probe := ReadyClusterProbe().(StaticProbe)
	probe.Present = map[string]bool{
		apiKey(kamajiGroup, kamajiKind): true,
	}
	r := &LifecycleManager{Client: cl, Helm: mem, Probe: probe}
	rep, err := r.EnsureKamaji(context.Background(), kamajiParams())
	if err != nil {
		t.Fatal(err)
	}
	if rep.Phase != kamajiPhaseUnmanagedPresent {
		t.Fatalf("phase=%s want %s", rep.Phase, kamajiPhaseUnmanagedPresent)
	}
	if mem.Upgrades != 0 {
		t.Fatal("must not upgrade unmanaged Kamaji")
	}
}

func TestEnsureKamajiLabelsControlPlane(t *testing.T) {
	node := &corev1.Node{ObjectMeta: metav1.ObjectMeta{Name: "bare"}}
	cl := fake.NewClientBuilder().WithScheme(kamajiTestScheme(t)).
		WithObjects(withLocalPathSC(), node).Build()
	r := &LifecycleManager{Client: cl, Helm: &MemoryHelmClient{}}
	if _, err := r.EnsureKamaji(context.Background(), kamajiParams()); err != nil {
		t.Fatal(err)
	}
	got := &corev1.Node{}
	if err := cl.Get(context.Background(), client.ObjectKey{Name: "bare"}, got); err != nil {
		t.Fatal(err)
	}
	if got.Labels[controlPlaneLabel] != "true" {
		t.Fatalf("labels=%v", got.Labels)
	}
}

func TestEnsureKamajiLeavesWorkersUnlabeled(t *testing.T) {
	worker := &corev1.Node{ObjectMeta: metav1.ObjectMeta{
		Name:   "worker",
		Labels: map[string]string{"node-role.kubernetes.io/worker": "true"},
	}}
	server := &corev1.Node{ObjectMeta: metav1.ObjectMeta{
		Name:   "server",
		Labels: map[string]string{masterRoleLabel: ""},
	}}
	tainted := &corev1.Node{ObjectMeta: metav1.ObjectMeta{Name: "tainted"}}
	tainted.Spec.Taints = []corev1.Taint{{Key: controlPlaneLabel, Effect: corev1.TaintEffectNoSchedule}}
	cl := fake.NewClientBuilder().WithScheme(kamajiTestScheme(t)).
		WithObjects(withLocalPathSC(), worker, server, tainted).Build()
	r := &LifecycleManager{Client: cl, Helm: &MemoryHelmClient{}}
	if _, err := r.EnsureKamaji(context.Background(), kamajiParams()); err != nil {
		t.Fatal(err)
	}
	got := func(name string) map[string]string {
		t.Helper()
		n := &corev1.Node{}
		if err := cl.Get(context.Background(), client.ObjectKey{Name: name}, n); err != nil {
			t.Fatal(err)
		}
		return n.Labels
	}
	if _, ok := got("worker")[controlPlaneLabel]; ok {
		t.Fatal("worker was labeled control-plane")
	}
	if got("server")[controlPlaneLabel] != "true" || got("tainted")[controlPlaneLabel] != "true" {
		t.Fatalf("server=%v tainted=%v", got("server"), got("tainted"))
	}
}

func TestEnsureKamajiDoesNotLabelAMultiNodeClusterWithoutAControlPlane(t *testing.T) {
	cl := fake.NewClientBuilder().WithScheme(kamajiTestScheme(t)).
		WithObjects(
			withLocalPathSC(),
			&corev1.Node{ObjectMeta: metav1.ObjectMeta{Name: "a"}},
			&corev1.Node{ObjectMeta: metav1.ObjectMeta{Name: "b"}},
		).Build()
	r := &LifecycleManager{Client: cl, Helm: &MemoryHelmClient{}}
	if _, err := r.EnsureKamaji(context.Background(), kamajiParams()); err != nil {
		t.Fatal(err)
	}
	for _, name := range []string{"a", "b"} {
		n := &corev1.Node{}
		if err := cl.Get(context.Background(), client.ObjectKey{Name: name}, n); err != nil {
			t.Fatal(err)
		}
		if _, ok := n.Labels[controlPlaneLabel]; ok {
			t.Fatalf("%s was labeled control-plane", name)
		}
	}
}
