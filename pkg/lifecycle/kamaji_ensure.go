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
	"errors"
	"fmt"

	corev1 "k8s.io/api/core/v1"
	storagev1 "k8s.io/api/storage/v1"
	apierrors "k8s.io/apimachinery/pkg/api/errors"
	"k8s.io/apimachinery/pkg/api/meta"
	"k8s.io/apimachinery/pkg/apis/meta/v1/unstructured"
	"k8s.io/apimachinery/pkg/runtime/schema"
	"sigs.k8s.io/controller-runtime/pkg/client"
)

const (
	controlPlaneLabel = "node-role.kubernetes.io/control-plane"
	masterRoleLabel   = "node-role.kubernetes.io/master"

	// DPUClusterReadyConditionType reports Kamaji + DPUCluster progress (H1).
	DPUClusterReadyConditionType = "VendorDPUClusterReady"

	kamajiPhasePending          = "Pending"
	kamajiPhaseInstalling       = "InstallingKamaji"
	kamajiPhaseWaitingCluster   = "WaitingCluster"
	kamajiPhaseReady            = "Ready"
	kamajiPhaseUnmanagedPresent = "UnmanagedKamajiPresent"
	kamajiPhaseBlocked          = "Blocked"
)

var kamajiCRDGVK = schema.GroupVersionKind{
	Group: "kamaji.clastix.io", Version: "v1alpha1", Kind: "TenantControlPlane",
}

// DPUClusterParams drives H1: EnsureKamaji then EnsureDPUCluster when Enabled.
type DPUClusterParams struct {
	Enabled      bool
	Name         string
	Namespace    string
	VIP          string
	Bridge       string
	VRRPID       int32
	StorageClass string
	MaxNodes     int64
}

// DPUClusterReport is observed Kamaji / DPUCluster state for conditions.
type DPUClusterReport struct {
	Phase   string
	Ready   bool
	Message string
}

// EnsureKamaji installs or adopts the pinned Kamaji chart, or accepts an
// unmanaged install when the CRD is already present (lab bring-up).
func (r *LifecycleManager) EnsureKamaji(ctx context.Context, p DPUClusterParams) (DPUClusterReport, error) {
	if r == nil || r.Client == nil {
		return DPUClusterReport{Phase: kamajiPhaseBlocked, Message: "no client"}, fmt.Errorf("client is required")
	}
	sc := p.StorageClass
	if sc == "" {
		sc = KamajiStorageClass
	}
	if err := r.ensureControlPlaneLabels(ctx); err != nil {
		return DPUClusterReport{Phase: kamajiPhaseBlocked, Message: err.Error()}, err
	}
	if err := r.requireStorageClass(ctx, sc); err != nil {
		return DPUClusterReport{Phase: kamajiPhaseBlocked, Message: err.Error()}, err
	}

	if r.Helm == nil {
		if r.kamajiCRDPresent(ctx) {
			return DPUClusterReport{
				Phase:   kamajiPhaseUnmanagedPresent,
				Message: "Kamaji CRD present; Helm client not wired",
			}, nil
		}
		return DPUClusterReport{
			Phase:   kamajiPhaseBlocked,
			Message: "Helm client is required to install Kamaji",
		}, fmt.Errorf("helm client is required to install Kamaji")
	}

	cfg := DefaultKamajiInstallConfig()
	if err := ValidateKamajiInstallConfig(cfg); err != nil {
		return DPUClusterReport{Phase: kamajiPhaseBlocked, Message: err.Error()}, err
	}

	key := releaseKey(cfg.Namespace, cfg.ReleaseName)
	unlock := defaultReleaseLocks.acquire(key)
	defer unlock()

	values := KamajiHelmValues(sc)
	rel, err := r.Helm.GetRelease(ctx, cfg.Namespace, cfg.ReleaseName)
	if errors.Is(err, ErrReleaseNotFound) {
		rel, err = r.Helm.Install(ctx, cfg, values)
		if err != nil {
			return DPUClusterReport{Phase: kamajiPhaseInstalling, Message: err.Error()}, err
		}
		return DPUClusterReport{
			Phase:   kamajiPhaseInstalling,
			Message: fmt.Sprintf("installed Kamaji %s", rel.ChartVersion),
		}, nil
	}
	if err != nil {
		return DPUClusterReport{Phase: kamajiPhaseBlocked, Message: err.Error()}, err
	}
	if !rel.ManagedByAdapter() {
		// Do not fight an unmanaged release. Proceed if the CRD exists.
		if r.kamajiCRDPresent(ctx) {
			return DPUClusterReport{
				Phase:   kamajiPhaseUnmanagedPresent,
				Message: "unmanaged Kamaji release present; leaving it alone",
			}, nil
		}
		return DPUClusterReport{
			Phase:   kamajiPhaseBlocked,
			Message: "unmanaged Kamaji release without usable CRD",
		}, fmt.Errorf("unmanaged Kamaji release %s/%s", rel.Namespace, rel.Name)
	}
	// Owned release at the pin: leave it (no forced upgrade on every reconcile).
	if rel.ChartVersion == cfg.ChartVersion {
		return DPUClusterReport{
			Phase:   kamajiPhaseWaitingCluster,
			Message: fmt.Sprintf("owned Kamaji %s present", rel.ChartVersion),
		}, nil
	}
	rel, err = r.Helm.Upgrade(ctx, cfg, values)
	if err != nil {
		return DPUClusterReport{Phase: kamajiPhaseInstalling, Message: err.Error()}, err
	}
	return DPUClusterReport{
		Phase:   kamajiPhaseInstalling,
		Message: fmt.Sprintf("upgraded Kamaji to %s", rel.ChartVersion),
	}, nil
}

func (r *LifecycleManager) kamajiCRDPresent(ctx context.Context) bool {
	probe := r.clusterProbe()
	if probe != nil && probe.HasAPI(kamajiCRDGVK.Group, kamajiCRDGVK.Kind, kamajiCRDGVK.Version) {
		return true
	}
	if r.Client == nil {
		return false
	}
	crd := &unstructured.Unstructured{}
	crd.SetGroupVersionKind(schema.GroupVersionKind{
		Group: "apiextensions.k8s.io", Version: "v1", Kind: "CustomResourceDefinition",
	})
	err := r.Client.Get(ctx, client.ObjectKey{Name: "tenantcontrolplanes.kamaji.clastix.io"}, crd)
	return err == nil
}

// dpuClusterNeedsRequeue is true until the Kamaji DPUCluster reports Ready.
func dpuClusterNeedsRequeue(rep DPUClusterReport) bool {
	if rep.Phase == "" {
		return false
	}
	return !rep.Ready && rep.Phase != kamajiPhasePending
}

func (r *LifecycleManager) requireStorageClass(ctx context.Context, name string) error {
	sc := &storagev1.StorageClass{}
	err := r.Client.Get(ctx, client.ObjectKey{Name: name}, sc)
	if apierrors.IsNotFound(err) || meta.IsNoMatchError(err) {
		return fmt.Errorf("StorageClass %q not found (needed for Kamaji etcd PVC)", name)
	}
	return err
}

// nodeIsControlPlane reports a node that already carries a control-plane
// role. A worker in a multi-node cluster does not.
func nodeIsControlPlane(node *corev1.Node) bool {
	if node.Labels != nil {
		if _, ok := node.Labels[controlPlaneLabel]; ok {
			return true
		}
		if _, ok := node.Labels[masterRoleLabel]; ok {
			return true
		}
	}
	for _, taint := range node.Spec.Taints {
		if taint.Key == controlPlaneLabel || taint.Key == masterRoleLabel {
			return true
		}
	}
	return false
}

// ensureControlPlaneLabels sets control-plane=true on nodes Kamaji and
// keepalived select. A one-node cluster gets the label on that node, because
// k3s often omits it. A larger cluster is labeled only on nodes that are
// already control planes. Workers are left alone.
func (r *LifecycleManager) ensureControlPlaneLabels(ctx context.Context) error {
	list := &corev1.NodeList{}
	if err := r.Client.List(ctx, list); err != nil {
		return fmt.Errorf("list nodes for control-plane label: %w", err)
	}
	soleNode := len(list.Items) == 1
	for i := range list.Items {
		node := &list.Items[i]
		if node.Labels[controlPlaneLabel] == "true" {
			continue
		}
		if !soleNode && !nodeIsControlPlane(node) {
			continue
		}
		base := node.DeepCopy()
		if node.Labels == nil {
			node.Labels = map[string]string{}
		}
		node.Labels[controlPlaneLabel] = "true"
		if err := r.Client.Patch(ctx, node, client.MergeFrom(base)); err != nil {
			return fmt.Errorf("label node %s control-plane=true: %w", node.Name, err)
		}
	}
	return nil
}

// ObserveDPUCluster reads the named DPUCluster phase for the H1 condition.
func (r *LifecycleManager) ObserveDPUCluster(ctx context.Context, p DPUClusterParams) DPUClusterReport {
	if r == nil || r.Client == nil || !p.Enabled {
		return DPUClusterReport{Phase: kamajiPhasePending, Message: "DPUCluster ensure disabled"}
	}
	name, ns := p.Name, p.Namespace
	if name == "" {
		name = "dpu-cluster-1"
	}
	if ns == "" {
		ns = DefaultNamespace
	}
	obj := &unstructured.Unstructured{}
	obj.SetGroupVersionKind(schema.GroupVersionKind{
		Group: "provisioning.dpu.nvidia.com", Version: "v1alpha1", Kind: "DPUCluster",
	})
	err := r.Client.Get(ctx, client.ObjectKey{Namespace: ns, Name: name}, obj)
	if apierrors.IsNotFound(err) || meta.IsNoMatchError(err) {
		return DPUClusterReport{Phase: kamajiPhaseWaitingCluster, Message: "DPUCluster not found yet"}
	}
	if err != nil {
		return DPUClusterReport{Phase: kamajiPhaseBlocked, Message: err.Error()}
	}
	phase, _, _ := unstructured.NestedString(obj.Object, "status", "phase")
	if phase == "Ready" {
		return DPUClusterReport{Phase: kamajiPhaseReady, Ready: true, Message: "DPUCluster Ready"}
	}
	if phase == "" {
		phase = "Unknown"
	}
	return DPUClusterReport{Phase: kamajiPhaseWaitingCluster, Message: "DPUCluster phase=" + phase}
}
