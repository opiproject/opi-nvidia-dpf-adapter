package nodelabel

import (
	"context"
	"testing"

	corev1 "k8s.io/api/core/v1"
	metav1 "k8s.io/apimachinery/pkg/apis/meta/v1"
	"k8s.io/apimachinery/pkg/apis/meta/v1/unstructured"
	"k8s.io/apimachinery/pkg/runtime/schema"
	ctrl "sigs.k8s.io/controller-runtime"
	"sigs.k8s.io/controller-runtime/pkg/client"
	"sigs.k8s.io/controller-runtime/pkg/client/fake"
)

const (
	gateNS      = "dpf-operator-system"
	gateCluster = "dpu-cluster-1"
	gateFlavor  = "dpf-lab-ovs-flavor"
)

// dpfObject builds a DPUCluster (phase set) or a DPUFlavor (phase ignored).
func dpfObject(gvk schema.GroupVersionKind, name, phase string) *unstructured.Unstructured {
	u := &unstructured.Unstructured{Object: map[string]interface{}{}}
	u.SetGroupVersionKind(gvk)
	u.SetName(name)
	u.SetNamespace(gateNS)
	if phase != "" {
		_ = unstructured.SetNestedField(u.Object, phase, "status", "phase")
	}
	return u
}

func gatedLabeler(t *testing.T, objs ...client.Object) (*DpuLabeler, client.Client) {
	t.Helper()
	all := append([]client.Object{
		&corev1.Node{ObjectMeta: metav1.ObjectMeta{
			Name:   "bf3",
			Labels: map[string]string{NFDDpuFeatureLabel: "true"},
		}},
	}, objs...)
	cl := fake.NewClientBuilder().WithScheme(labelerScheme(t)).WithObjects(all...).Build()
	r := &DpuLabeler{Client: cl, Gate: &DpuGate{
		ClusterName: gateCluster, ClusterNamespace: gateNS, FlavorName: gateFlavor,
	}}
	return r, cl
}

func reconcileGated(t *testing.T, r *DpuLabeler) ctrl.Result {
	t.Helper()
	res, err := r.Reconcile(context.Background(), ctrl.Request{NamespacedName: client.ObjectKey{Name: "bf3"}})
	if err != nil {
		t.Fatal(err)
	}
	return res
}

// A2 gate: no dpu=true until the DPUCluster is Ready and the flavor exists.
func TestGateHoldsLabelUntilDPUClusterAndFlavorReady(t *testing.T) {
	cases := []struct {
		name string
		objs []client.Object
	}{
		{"no DPUCluster", nil},
		{"DPUCluster Pending", []client.Object{dpfObject(dpuClusterGVK, gateCluster, "Pending")}},
		{"DPUCluster Ready, no flavor", []client.Object{dpfObject(dpuClusterGVK, gateCluster, "Ready")}},
		{"flavor only", []client.Object{dpfObject(dpuFlavorGVK, gateFlavor, "")}},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			r, cl := gatedLabeler(t, tc.objs...)
			res := reconcileGated(t, r)
			if _, ok := getLabels(t, cl, "bf3")[DpuLabel]; ok {
				t.Fatal("dpu=true set while the gate is closed")
			}
			if res.RequeueAfter <= 0 {
				t.Fatal("closed gate should requeue")
			}
		})
	}
}

func TestGateOpensWhenDPUClusterReadyAndFlavorExists(t *testing.T) {
	r, cl := gatedLabeler(t,
		dpfObject(dpuClusterGVK, gateCluster, "Ready"),
		dpfObject(dpuFlavorGVK, gateFlavor, ""),
	)
	res := reconcileGated(t, r)
	if got := getLabels(t, cl, "bf3")[DpuLabel]; got != "true" {
		t.Fatalf("dpu label = %q, want true once the gate is open", got)
	}
	if res.RequeueAfter != 0 {
		t.Fatalf("open gate should not requeue, got %v", res.RequeueAfter)
	}
}

// A closed gate must not remove a label that was already set.
func TestGateDoesNotRemoveExistingLabel(t *testing.T) {
	cl := fake.NewClientBuilder().WithScheme(labelerScheme(t)).WithObjects(
		&corev1.Node{ObjectMeta: metav1.ObjectMeta{
			Name:   "bf3",
			Labels: map[string]string{NFDDpuFeatureLabel: "true", DpuLabel: "true"},
		}},
	).Build()
	r := &DpuLabeler{Client: cl, Gate: &DpuGate{ClusterName: gateCluster, ClusterNamespace: gateNS}}
	reconcileGated(t, r)
	if got := getLabels(t, cl, "bf3")[DpuLabel]; got != "true" {
		t.Fatalf("dpu label = %q, want it kept", got)
	}
}

// Without a gate the label is copied straight away (unchanged behaviour).
func TestNoGateCopiesLabelImmediately(t *testing.T) {
	cl := fake.NewClientBuilder().WithScheme(labelerScheme(t)).WithObjects(
		node("bf3", map[string]string{NFDDpuFeatureLabel: "true"}),
	).Build()
	res := reconcileGated(t, &DpuLabeler{Client: cl})
	if got := getLabels(t, cl, "bf3")[DpuLabel]; got != "true" {
		t.Fatalf("dpu label = %q, want true", got)
	}
	if res.RequeueAfter != 0 {
		t.Fatal("ungated label should not requeue")
	}
}
