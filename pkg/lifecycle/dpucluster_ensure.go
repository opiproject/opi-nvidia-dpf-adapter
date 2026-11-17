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
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"fmt"

	apierrors "k8s.io/apimachinery/pkg/api/errors"
	"k8s.io/apimachinery/pkg/api/meta"
	metav1 "k8s.io/apimachinery/pkg/apis/meta/v1"
	"k8s.io/apimachinery/pkg/apis/meta/v1/unstructured"
	"k8s.io/apimachinery/pkg/runtime/schema"
	"k8s.io/apimachinery/pkg/types"
	"sigs.k8s.io/controller-runtime/pkg/client"
)

const (
	dpuClusterSpecHashAnnotation = "opi.nvidia.com/dpucluster-spec-sha256"
	defaultDPUClusterName        = "dpu-cluster-1"
	defaultDPUClusterVRRPID      = int32(126)
	defaultDPUClusterMaxNodes    = int64(10)
)

var dpuClusterGVK = schema.GroupVersionKind{
	Group: "provisioning.dpu.nvidia.com", Version: "v1alpha1", Kind: "DPUCluster",
}

// LabDPUCluster renders the Kamaji DPUCluster from flags (H1).
func LabDPUCluster(p DPUClusterParams) *unstructured.Unstructured {
	name := p.Name
	if name == "" {
		name = defaultDPUClusterName
	}
	ns := p.Namespace
	if ns == "" {
		ns = DefaultNamespace
	}
	vrrp := p.VRRPID
	if vrrp == 0 {
		vrrp = defaultDPUClusterVRRPID
	}
	maxNodes := p.MaxNodes
	if maxNodes == 0 {
		maxNodes = defaultDPUClusterMaxNodes
	}
	u := &unstructured.Unstructured{Object: map[string]any{
		"spec": map[string]any{
			"type":     "kamaji",
			"maxNodes": maxNodes,
			"clusterEndpoint": map[string]any{
				"keepalived": map[string]any{
					"interface":       p.Bridge,
					"vip":             p.VIP,
					"virtualRouterID": int64(vrrp),
					"nodeSelector": map[string]any{
						controlPlaneLabel: "true",
					},
				},
			},
		},
	}}
	u.SetGroupVersionKind(dpuClusterGVK)
	u.SetName(name)
	u.SetNamespace(ns)
	u.SetLabels(map[string]string{
		"app.kubernetes.io/managed-by": ReleaseOwner,
		"app.kubernetes.io/component":  "dpu-cluster",
	})
	return u
}

// EnsureDPUCluster creates or adopts the default Kamaji DPUCluster and sets
// DpuOperatorConfig as owner. Requires VIP and Bridge when Enabled.
func (r *LifecycleManager) EnsureDPUCluster(
	ctx context.Context, owner *unstructured.Unstructured, p DPUClusterParams,
) error {
	if r == nil || r.Client == nil {
		return fmt.Errorf("client is required")
	}
	if !p.Enabled {
		return nil
	}
	if p.VIP == "" || p.Bridge == "" {
		return fmt.Errorf("dpu-cluster-vip and dpu-cluster-bridge are required when ensure-dpu-cluster is set")
	}
	if !r.kamajiCRDPresent(ctx) {
		return fmt.Errorf("Kamaji TenantControlPlane CRD not present yet")
	}
	desired := LabDPUCluster(p)
	raw, err := json.Marshal(desired.Object["spec"])
	if err != nil {
		return fmt.Errorf("hash DPUCluster spec: %w", err)
	}
	sum := sha256.Sum256(raw)
	hash := hex.EncodeToString(sum[:])
	ann := desired.GetAnnotations()
	if ann == nil {
		ann = map[string]string{}
	}
	ann[dpuClusterSpecHashAnnotation] = hash
	desired.SetAnnotations(ann)

	isController := true
	desired.SetOwnerReferences([]metav1.OwnerReference{{
		APIVersion: DpuOperatorConfigGVK.GroupVersion().String(),
		Kind:       DpuOperatorConfigGVK.Kind,
		Name:       owner.GetName(),
		UID:        owner.GetUID(),
		Controller: &isController,
	}})

	key := types.NamespacedName{Namespace: desired.GetNamespace(), Name: desired.GetName()}
	existing := &unstructured.Unstructured{}
	existing.SetGroupVersionKind(dpuClusterGVK)
	err = r.Client.Get(ctx, key, existing)
	if apierrors.IsNotFound(err) || meta.IsNoMatchError(err) {
		if createErr := r.Client.Create(ctx, desired); createErr != nil {
			if meta.IsNoMatchError(createErr) {
				return fmt.Errorf("DPUCluster CRD not served yet (is Kamaji/DPF ready?): %w", createErr)
			}
			return createErr
		}
		return nil
	}
	if err != nil {
		return err
	}
	if existing.GetAnnotations()[dpuClusterSpecHashAnnotation] == hash && len(existing.GetOwnerReferences()) > 0 {
		return nil
	}
	existing.Object["spec"] = desired.Object["spec"]
	existing.SetAnnotations(desired.GetAnnotations())
	existing.SetOwnerReferences(desired.GetOwnerReferences())
	existing.SetLabels(desired.GetLabels())
	return r.Client.Update(ctx, existing)
}
