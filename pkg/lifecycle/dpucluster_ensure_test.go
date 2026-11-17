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

	metav1 "k8s.io/apimachinery/pkg/apis/meta/v1"
	"k8s.io/apimachinery/pkg/apis/meta/v1/unstructured"
	apiruntime "k8s.io/apimachinery/pkg/runtime"
	"k8s.io/apimachinery/pkg/types"
	"sigs.k8s.io/controller-runtime/pkg/client"
	"sigs.k8s.io/controller-runtime/pkg/client/fake"
)

func dpuClusterTestScheme(t *testing.T) *apiruntime.Scheme {
	t.Helper()
	s := apiruntime.NewScheme()
	s.AddKnownTypeWithName(dpuClusterGVK, &unstructured.Unstructured{})
	s.AddKnownTypeWithName(dpuClusterGVK.GroupVersion().WithKind("DPUClusterList"), &unstructured.UnstructuredList{})
	metav1.AddToGroupVersion(s, dpuClusterGVK.GroupVersion())
	return s
}

func kamajiReadyProbe() ClusterProbe {
	p := ReadyClusterProbe().(StaticProbe)
	if p.Present == nil {
		p.Present = map[string]bool{}
	}
	p.Present[apiKey(kamajiGroup, kamajiKind)] = true
	return p
}

func getLabDPUCluster(t *testing.T, cl client.Client, p DPUClusterParams) *unstructured.Unstructured {
	t.Helper()
	u := &unstructured.Unstructured{}
	u.SetGroupVersionKind(dpuClusterGVK)
	key := types.NamespacedName{Namespace: p.Namespace, Name: p.Name}
	if key.Namespace == "" {
		key.Namespace = DefaultNamespace
	}
	if key.Name == "" {
		key.Name = defaultDPUClusterName
	}
	if err := cl.Get(context.Background(), key, u); err != nil {
		t.Fatal(err)
	}
	return u
}

func TestLabDPUClusterRendersKeepalived(t *testing.T) {
	u := LabDPUCluster(kamajiParams())
	vip, _, _ := unstructured.NestedString(u.Object, "spec", "clusterEndpoint", "keepalived", "vip")
	iface, _, _ := unstructured.NestedString(u.Object, "spec", "clusterEndpoint", "keepalived", "interface")
	typ, _, _ := unstructured.NestedString(u.Object, "spec", "type")
	if typ != "kamaji" || vip != "172.22.1.200" || iface != "br-dpu" {
		t.Fatalf("got type=%s vip=%s iface=%s", typ, vip, iface)
	}
}

func TestEnsureDPUClusterCreatesOwned(t *testing.T) {
	cl := fake.NewClientBuilder().WithScheme(dpuClusterTestScheme(t)).Build()
	p := kamajiParams()
	r := &LifecycleManager{Client: cl, Probe: kamajiReadyProbe()}
	owner := dpuOperatorConfigOwner()
	if err := r.EnsureDPUCluster(context.Background(), owner, p); err != nil {
		t.Fatal(err)
	}
	got := getLabDPUCluster(t, cl, p)
	refs := got.GetOwnerReferences()
	if len(refs) != 1 || refs[0].UID != owner.GetUID() || refs[0].Controller == nil || !*refs[0].Controller {
		t.Fatalf("ownerRefs=%v", refs)
	}
	if got.GetAnnotations()[dpuClusterSpecHashAnnotation] == "" {
		t.Fatal("missing spec hash annotation")
	}
}

func TestEnsureDPUClusterNoOpOnHashMatch(t *testing.T) {
	cl := fake.NewClientBuilder().WithScheme(dpuClusterTestScheme(t)).Build()
	p := kamajiParams()
	r := &LifecycleManager{Client: cl, Probe: kamajiReadyProbe()}
	owner := dpuOperatorConfigOwner()
	if err := r.EnsureDPUCluster(context.Background(), owner, p); err != nil {
		t.Fatal(err)
	}
	before := getLabDPUCluster(t, cl, p).GetResourceVersion()
	if err := r.EnsureDPUCluster(context.Background(), owner, p); err != nil {
		t.Fatal(err)
	}
	after := getLabDPUCluster(t, cl, p).GetResourceVersion()
	if after != before {
		t.Fatalf("resourceVersion changed %s -> %s", before, after)
	}
}

func TestEnsureDPUClusterAdoptsUnowned(t *testing.T) {
	p := kamajiParams()
	existing := LabDPUCluster(p)
	cl := fake.NewClientBuilder().WithScheme(dpuClusterTestScheme(t)).WithObjects(existing).Build()
	r := &LifecycleManager{Client: cl, Probe: kamajiReadyProbe()}
	owner := dpuOperatorConfigOwner()
	if err := r.EnsureDPUCluster(context.Background(), owner, p); err != nil {
		t.Fatal(err)
	}
	got := getLabDPUCluster(t, cl, p)
	if len(got.GetOwnerReferences()) != 1 || got.GetOwnerReferences()[0].UID != owner.GetUID() {
		t.Fatalf("ownerRefs=%v", got.GetOwnerReferences())
	}
}

func TestEnsureDPUClusterGatesOnMissingKamajiCRD(t *testing.T) {
	cl := fake.NewClientBuilder().WithScheme(dpuClusterTestScheme(t)).Build()
	r := &LifecycleManager{Client: cl, Probe: ReadyClusterProbe()}
	err := r.EnsureDPUCluster(context.Background(), dpuOperatorConfigOwner(), kamajiParams())
	if err == nil {
		t.Fatal("expected Kamaji CRD gate")
	}
}

func TestEnsureDPUClusterRequiresVIPBridge(t *testing.T) {
	cl := fake.NewClientBuilder().WithScheme(dpuClusterTestScheme(t)).Build()
	r := &LifecycleManager{Client: cl, Probe: kamajiReadyProbe()}
	p := kamajiParams()
	p.VIP = ""
	if err := r.EnsureDPUCluster(context.Background(), dpuOperatorConfigOwner(), p); err == nil {
		t.Fatal("expected VIP/bridge validation")
	}
}

func TestObserveDPUClusterReady(t *testing.T) {
	p := kamajiParams()
	u := LabDPUCluster(p)
	_ = unstructured.SetNestedField(u.Object, "Ready", "status", "phase")
	cl := fake.NewClientBuilder().WithScheme(dpuClusterTestScheme(t)).WithObjects(u).Build()
	r := &LifecycleManager{Client: cl}
	rep := r.ObserveDPUCluster(context.Background(), p)
	if !rep.Ready || rep.Phase != kamajiPhaseReady {
		t.Fatalf("rep=%+v", rep)
	}
	if dpuClusterNeedsRequeue(rep) {
		t.Fatal("Ready should not requeue")
	}
}
