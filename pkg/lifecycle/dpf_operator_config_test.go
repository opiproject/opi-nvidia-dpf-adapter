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
	"testing"
	"time"

	metav1 "k8s.io/apimachinery/pkg/apis/meta/v1"
	"k8s.io/apimachinery/pkg/apis/meta/v1/unstructured"
	"k8s.io/apimachinery/pkg/types"
	"sigs.k8s.io/controller-runtime/pkg/client/fake"
)

func TestEnsureDPFOperatorConfigCreatesWhenMissing(t *testing.T) {
	sch := lcmScheme()
	cl := fake.NewClientBuilder().WithScheme(sch).Build()
	r := &LifecycleManager{Client: cl, Scheme: sch}
	if err := r.EnsureDPFOperatorConfig(context.Background(), ReadyClusterProbe()); err != nil {
		t.Fatalf("EnsureDPFOperatorConfig: %v", err)
	}
	got := &unstructured.Unstructured{}
	got.SetGroupVersionKind(DPFOperatorConfigGVK)
	if err := cl.Get(context.Background(), types.NamespacedName{
		Namespace: DefaultNamespace, Name: dpfOperatorConfigName,
	}, got); err != nil {
		t.Fatalf("get created config: %v", err)
	}
	argo, _, _ := unstructured.NestedString(got.Object, "spec", "overrides", "argoCDNamespace")
	if argo != argoCDNamespaceLab {
		t.Errorf("argoCDNamespace=%q, want %q", argo, argoCDNamespaceLab)
	}
	_, found, _ := unstructured.NestedMap(got.Object, "spec", "provisioningController", "installInterface", "installViaHostAgent")
	if !found {
		t.Fatal("expected installViaHostAgent in spec")
	}
	kamajiDisable, found, _ := unstructured.NestedBool(got.Object, "spec", "kamajiClusterManager", "disable")
	if !found || kamajiDisable {
		t.Fatalf("kamajiClusterManager.disable=%v found=%v, want false (lab uses Kamaji DPUCluster)", kamajiDisable, found)
	}
	staticDisable, found, _ := unstructured.NestedBool(got.Object, "spec", "staticClusterManager", "disable")
	if !found || !staticDisable {
		t.Fatalf("staticClusterManager.disable=%v found=%v, want true", staticDisable, found)
	}
}

func TestEnsureDPFOperatorConfigNoopWhenPresent(t *testing.T) {
	sch := lcmScheme()
	existing := newLabDPFOperatorConfig()
	if err := unstructured.SetNestedField(existing.Object, "custom-argo", "spec", "overrides", "argoCDNamespace"); err != nil {
		t.Fatal(err)
	}
	cl := fake.NewClientBuilder().WithScheme(sch).WithObjects(existing).Build()
	r := &LifecycleManager{Client: cl, Scheme: sch}
	if err := r.EnsureDPFOperatorConfig(context.Background(), ReadyClusterProbe()); err != nil {
		t.Fatalf("EnsureDPFOperatorConfig: %v", err)
	}
	got := &unstructured.Unstructured{}
	got.SetGroupVersionKind(DPFOperatorConfigGVK)
	if err := cl.Get(context.Background(), types.NamespacedName{
		Namespace: DefaultNamespace, Name: dpfOperatorConfigName,
	}, got); err != nil {
		t.Fatal(err)
	}
	argo, _, _ := unstructured.NestedString(got.Object, "spec", "overrides", "argoCDNamespace")
	if argo != "custom-argo" {
		t.Fatalf("overwrote live spec: argoCDNamespace=%q", argo)
	}
}

func TestEnsureDPFOperatorConfigEnablesKamajiWhenEnsuringCluster(t *testing.T) {
	sch := lcmScheme()
	existing := newLabDPFOperatorConfig()
	if err := unstructured.SetNestedField(existing.Object, true, "spec", "kamajiClusterManager", "disable"); err != nil {
		t.Fatal(err)
	}
	if err := unstructured.SetNestedField(existing.Object, false, "spec", "staticClusterManager", "disable"); err != nil {
		t.Fatal(err)
	}
	if err := unstructured.SetNestedField(existing.Object, "custom-argo", "spec", "overrides", "argoCDNamespace"); err != nil {
		t.Fatal(err)
	}
	cl := fake.NewClientBuilder().WithScheme(sch).WithObjects(existing).Build()
	r := &LifecycleManager{Client: cl, Scheme: sch, DPUCluster: &DPUClusterParams{Enabled: true}}
	if err := r.EnsureDPFOperatorConfig(context.Background(), ReadyClusterProbe()); err != nil {
		t.Fatal(err)
	}
	got := &unstructured.Unstructured{}
	got.SetGroupVersionKind(DPFOperatorConfigGVK)
	if err := cl.Get(context.Background(), types.NamespacedName{
		Namespace: DefaultNamespace, Name: dpfOperatorConfigName,
	}, got); err != nil {
		t.Fatal(err)
	}
	kamajiDisable, _, _ := unstructured.NestedBool(got.Object, "spec", "kamajiClusterManager", "disable")
	staticDisable, _, _ := unstructured.NestedBool(got.Object, "spec", "staticClusterManager", "disable")
	argo, _, _ := unstructured.NestedString(got.Object, "spec", "overrides", "argoCDNamespace")
	if kamajiDisable || !staticDisable || argo != "custom-argo" {
		t.Fatalf("kamajiDisable=%v staticDisable=%v argo=%q", kamajiDisable, staticDisable, argo)
	}
}

func TestEnsureDPFOperatorConfigLeavesKamajiDisabledWithoutFlag(t *testing.T) {
	sch := lcmScheme()
	existing := newLabDPFOperatorConfig()
	if err := unstructured.SetNestedField(existing.Object, true, "spec", "kamajiClusterManager", "disable"); err != nil {
		t.Fatal(err)
	}
	cl := fake.NewClientBuilder().WithScheme(sch).WithObjects(existing).Build()
	r := &LifecycleManager{Client: cl, Scheme: sch}
	if err := r.EnsureDPFOperatorConfig(context.Background(), ReadyClusterProbe()); err != nil {
		t.Fatal(err)
	}
	got := &unstructured.Unstructured{}
	got.SetGroupVersionKind(DPFOperatorConfigGVK)
	if err := cl.Get(context.Background(), types.NamespacedName{
		Namespace: DefaultNamespace, Name: dpfOperatorConfigName,
	}, got); err != nil {
		t.Fatal(err)
	}
	kamajiDisable, found, _ := unstructured.NestedBool(got.Object, "spec", "kamajiClusterManager", "disable")
	if !found || !kamajiDisable {
		t.Fatalf("kamajiClusterManager.disable=%v found=%v, want true", kamajiDisable, found)
	}
}

func TestEnsureDPFOperatorConfigUnstickTerminating(t *testing.T) {
	sch := lcmScheme()
	stuck := newLabDPFOperatorConfig()
	stuck.SetFinalizers([]string{"provisioning.dpu.nvidia.com/protection"})
	now := metav1.NewTime(time.Now())
	stuck.SetDeletionTimestamp(&now)
	cl := fake.NewClientBuilder().WithScheme(sch).WithObjects(stuck).Build()
	r := &LifecycleManager{Client: cl, Scheme: sch}
	err := r.EnsureDPFOperatorConfig(context.Background(), ReadyClusterProbe())
	if err == nil {
		t.Fatal("want requeue error while object is still terminating")
	}
	got := &unstructured.Unstructured{}
	got.SetGroupVersionKind(DPFOperatorConfigGVK)
	if getErr := cl.Get(context.Background(), types.NamespacedName{
		Namespace: DefaultNamespace, Name: dpfOperatorConfigName,
	}, got); getErr != nil {
		// Fake client may GC after finalizers clear — also OK.
		return
	}
	if len(got.GetFinalizers()) != 0 {
		t.Fatalf("finalizers not cleared: %v", got.GetFinalizers())
	}
}

func TestEnsureDPFOperatorConfigSkipsWithoutCRD(t *testing.T) {
	sch := lcmScheme()
	cl := fake.NewClientBuilder().WithScheme(sch).Build()
	r := &LifecycleManager{Client: cl, Scheme: sch}
	probe := StaticProbe{Version: SupportedKubernetesVersion, Present: map[string]bool{}}
	if err := r.EnsureDPFOperatorConfig(context.Background(), probe); err != nil {
		t.Fatalf("EnsureDPFOperatorConfig: %v", err)
	}
	got := &unstructured.Unstructured{}
	got.SetGroupVersionKind(DPFOperatorConfigGVK)
	err := cl.Get(context.Background(), types.NamespacedName{
		Namespace: DefaultNamespace, Name: dpfOperatorConfigName,
	}, got)
	if err == nil {
		t.Fatal("must not create when DPFOperatorConfig CRD is absent")
	}
}

func TestEnsureInstalledCreatesDPFOperatorConfig(t *testing.T) {
	sch := lcmScheme()
	obj := configWithVersion(VendorNVIDIA, "v26.4.0")
	cl := fake.NewClientBuilder().WithScheme(sch).
		WithObjects(obj).WithStatusSubresource(obj).Build()
	rec := &recordingInstaller{result: InstallResult{
		Action: InstallDetected, Present: true, Version: "v26.4.0",
	}}
	r := &LifecycleManager{Client: cl, Scheme: sch, Installer: rec, Probe: ReadyClusterProbe()}
	out, err := r.EnsureInstalled(context.Background(), obj)
	if err != nil {
		t.Fatalf("EnsureInstalled: %v", err)
	}
	if !out.Install.Present {
		t.Fatalf("install = %+v", out.Install)
	}
	got := &unstructured.Unstructured{}
	got.SetGroupVersionKind(DPFOperatorConfigGVK)
	if err := cl.Get(context.Background(), types.NamespacedName{
		Namespace: DefaultNamespace, Name: dpfOperatorConfigName,
	}, got); err != nil {
		t.Fatalf("DPFOperatorConfig not created via EnsureInstalled: %v", err)
	}
}
