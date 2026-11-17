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

// Package nodelabel copies the Node Feature Discovery DPU feature label onto
// the bare dpu=true label that dpu-daemon selects on. NFD stores a key without
// a slash under feature.node.kubernetes.io/, so the daemon never sees it.
package nodelabel

import (
	"context"
	"time"

	corev1 "k8s.io/api/core/v1"
	apierrors "k8s.io/apimachinery/pkg/api/errors"
	"k8s.io/apimachinery/pkg/api/meta"
	"k8s.io/apimachinery/pkg/apis/meta/v1/unstructured"
	"k8s.io/apimachinery/pkg/runtime/schema"
	ctrl "sigs.k8s.io/controller-runtime"
	"sigs.k8s.io/controller-runtime/pkg/client"
)

const (
	// NFDDpuFeatureLabel is set by the NodeFeatureRule that matches BlueField
	// PCI functions (config/samples/nodefeaturerule-bluefield-dpu.yaml).
	NFDDpuFeatureLabel = "feature.node.kubernetes.io/dpu"
	// DpuLabel is the bare label dpu-daemon selects on.
	DpuLabel = "dpu"

	// gateRetry is how often a closed gate is checked again.
	gateRetry = 30 * time.Second
)

var (
	dpuClusterGVK = schema.GroupVersionKind{Group: "provisioning.dpu.nvidia.com", Version: "v1alpha1", Kind: "DPUCluster"}
	dpuFlavorGVK  = schema.GroupVersionKind{Group: "provisioning.dpu.nvidia.com", Version: "v1alpha1", Kind: "DPUFlavor"}
)

// DpuGate holds dpu=true back until DPF can take a host. dpu-daemon creates
// the host DataProcessingUnit once it sees the label, and that starts the
// flash, so the DPUCluster and flavor must exist first.
type DpuGate struct {
	// ClusterName is a DPUCluster that must report status.phase Ready.
	ClusterName string
	// ClusterNamespace is the namespace of the DPUCluster and the flavor.
	ClusterNamespace string
	// FlavorName is a DPUFlavor that must exist. Empty skips the check.
	FlavorName string
}

// DpuLabeler adds dpu=true to every node that NFD marks with the DPU feature.
//
// It only adds the label. Removing the NFD feature label does not remove
// dpu=true, because an enrolled host keeps its inventory after the last card
// is unplugged. To stop a host, remove dpu=true by hand or run teardown.
type DpuLabeler struct {
	client.Client
	// Gate is optional. nil copies the label as soon as NFD reports it.
	Gate *DpuGate
}

// +kubebuilder:rbac:groups="",resources=nodes,verbs=get;list;watch;patch

// Reconcile copies the NFD DPU feature label onto dpu=true when it is missing
// and the gate, if any, is open.
func (r *DpuLabeler) Reconcile(ctx context.Context, req ctrl.Request) (ctrl.Result, error) {
	node := &corev1.Node{}
	if err := r.Get(ctx, req.NamespacedName, node); err != nil {
		return ctrl.Result{}, client.IgnoreNotFound(err)
	}
	if node.Labels[NFDDpuFeatureLabel] != "true" || node.Labels[DpuLabel] == "true" {
		return ctrl.Result{}, nil
	}
	open, err := r.gateOpen(ctx)
	if err != nil {
		return ctrl.Result{}, err
	}
	if !open {
		return ctrl.Result{RequeueAfter: gateRetry}, nil
	}
	base := node.DeepCopy()
	if node.Labels == nil {
		node.Labels = map[string]string{}
	}
	node.Labels[DpuLabel] = "true"
	return ctrl.Result{}, r.Patch(ctx, node, client.MergeFrom(base))
}

// gateOpen reports whether the DPUCluster is Ready and the flavor exists.
// A missing object, or a missing DPUCluster CRD (DPF not installed yet), keeps
// the gate closed. Other API errors are returned so the request is retried.
func (r *DpuLabeler) gateOpen(ctx context.Context) (bool, error) {
	if r.Gate == nil {
		return true, nil
	}
	cluster := &unstructured.Unstructured{}
	cluster.SetGroupVersionKind(dpuClusterGVK)
	err := r.Get(ctx, client.ObjectKey{Namespace: r.Gate.ClusterNamespace, Name: r.Gate.ClusterName}, cluster)
	if err != nil {
		if apierrors.IsNotFound(err) || meta.IsNoMatchError(err) {
			return false, nil
		}
		return false, err
	}
	phase, _, _ := unstructured.NestedString(cluster.Object, "status", "phase")
	if phase != "Ready" {
		return false, nil
	}
	if r.Gate.FlavorName == "" {
		return true, nil
	}
	flavor := &unstructured.Unstructured{}
	flavor.SetGroupVersionKind(dpuFlavorGVK)
	err = r.Get(ctx, client.ObjectKey{Namespace: r.Gate.ClusterNamespace, Name: r.Gate.FlavorName}, flavor)
	if err != nil {
		if apierrors.IsNotFound(err) || meta.IsNoMatchError(err) {
			return false, nil
		}
		return false, err
	}
	return true, nil
}

// SetupWithManager registers the labeler to watch Nodes.
func (r *DpuLabeler) SetupWithManager(mgr ctrl.Manager) error {
	return ctrl.NewControllerManagedBy(mgr).
		For(&corev1.Node{}).
		Named("dpu-node-labeler").
		Complete(r)
}
