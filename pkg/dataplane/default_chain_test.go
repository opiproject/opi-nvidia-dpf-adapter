/*
Copyright 2026.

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

package dataplane

import (
	"context"
	"testing"

	metav1 "k8s.io/apimachinery/pkg/apis/meta/v1"
	"k8s.io/apimachinery/pkg/apis/meta/v1/unstructured"
	"k8s.io/apimachinery/pkg/runtime"
	"k8s.io/apimachinery/pkg/runtime/schema"
	"k8s.io/apimachinery/pkg/types"
	"sigs.k8s.io/controller-runtime/pkg/client"
	"sigs.k8s.io/controller-runtime/pkg/client/fake"
	"sigs.k8s.io/controller-runtime/pkg/reconcile"
)

func TestDefaultChainBeforePodsAndYieldsToSFC(t *testing.T) {
	scheme := runtime.NewScheme()
	for _, gvk := range []schema.GroupVersionKind{dpuGVK, ifcGVK, chnGVK, sfcGVK} {
		scheme.AddKnownTypeWithName(gvk, &unstructured.Unstructured{})
		scheme.AddKnownTypeWithName(gvk.GroupVersion().WithKind(gvk.Kind+"List"), &unstructured.UnstructuredList{})
		metav1.AddToGroupVersion(scheme, gvk.GroupVersion())
	}
	dpu := &unstructured.Unstructured{Object: map[string]any{
		"apiVersion": "provisioning.dpu.nvidia.com/v1alpha1",
		"kind":       "DPU",
		"metadata": map[string]any{
			"name":      "dh5-bluefield-3",
			"namespace": "dpf-operator-system",
		},
		"spec":   map[string]any{"dpuNodeName": "dh5"},
		"status": map[string]any{"phase": "Ready"},
	}}
	dpu.SetGroupVersionKind(dpuGVK)
	cl := fake.NewClientBuilder().WithScheme(scheme).WithObjects(dpu).Build()
	r := &DefaultChainReconciler{Client: cl}
	req := reconcile.Request{NamespacedName: types.NamespacedName{Namespace: "dpf-operator-system", Name: "dh5-bluefield-3"}}
	if _, err := r.Reconcile(context.Background(), req); err != nil {
		t.Fatal(err)
	}
	p0 := UplinkInterface("dpf-operator-system", "dh5-bluefield-3")
	if err := cl.Get(context.Background(), client.ObjectKeyFromObject(p0), p0); err != nil {
		t.Fatal("p0 interface:", err)
	}
	chain := DefaultChain("dpf-operator-system", "dh5-bluefield-3", nil)
	if err := cl.Get(context.Background(), client.ObjectKeyFromObject(chain), chain); err != nil {
		t.Fatal("default chain:", err)
	}
	ports, _, _ := unstructured.NestedSlice(chain.Object, "spec", "template", "spec", "template", "spec", "switches")
	if len(ports) != 1 {
		t.Fatalf("switches=%d, want the p0-only chain", len(ports))
	}

	sfc := &unstructured.Unstructured{Object: map[string]any{
		"apiVersion": "config.openshift.io/v1",
		"kind":       "ServiceFunctionChain",
		"metadata":   map[string]any{"name": "parity-sfc", "namespace": "default"},
		"spec":       map[string]any{"nodeSelector": map[string]any{"kubernetes.io/hostname": "dh5"}},
	}}
	sfc.SetGroupVersionKind(sfcGVK)
	if err := cl.Create(context.Background(), sfc); err != nil {
		t.Fatal(err)
	}
	if _, err := r.Reconcile(context.Background(), req); err != nil {
		t.Fatal(err)
	}
	if err := cl.Get(context.Background(), client.ObjectKeyFromObject(chain), chain); err == nil {
		t.Fatal("default chain must leave while an SFC holds the host")
	}
	if err := cl.Get(context.Background(), client.ObjectKeyFromObject(p0), p0); err != nil {
		t.Fatal("p0 stays while the SFC is in place:", err)
	}
}
