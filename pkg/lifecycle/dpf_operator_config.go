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

package lifecycle

import (
	"context"
	"fmt"

	apierrors "k8s.io/apimachinery/pkg/api/errors"
	"k8s.io/apimachinery/pkg/api/meta"
	"k8s.io/apimachinery/pkg/apis/meta/v1/unstructured"
	"k8s.io/apimachinery/pkg/runtime/schema"
	"k8s.io/apimachinery/pkg/types"
	"sigs.k8s.io/controller-runtime/pkg/client"
)

const (
	dpfOperatorConfigName = "dpfoperatorconfig"
	dpfOperatorGroup      = "operator.dpu.nvidia.com"
	argoCDNamespaceLab    = "argocd"
)

// DPFOperatorConfigGVK is the NVIDIA singleton that unlocks sibling controllers.
var DPFOperatorConfigGVK = schema.GroupVersionKind{
	Group:   dpfOperatorGroup,
	Version: vendorAPIVersion,
	Kind:    "DPFOperatorConfig",
}

// EnsureDPFOperatorConfig creates the lab DPFOperatorConfig when absent.
// A live object is left alone, except when this manager is ensuring a Kamaji
// DPUCluster: then kamajiClusterManager is enabled and staticClusterManager
// is disabled. Terminating objects are unstuck so a recreate can proceed.
// No-op when the CRD is not served yet or Client is nil.
func (r *LifecycleManager) EnsureDPFOperatorConfig(ctx context.Context, probe ClusterProbe) error {
	if r == nil || r.Client == nil {
		return nil
	}
	if probe == nil || !probe.HasAPI(dpfOperatorGroup, "DPFOperatorConfig", vendorAPIVersion) {
		return nil
	}

	key := types.NamespacedName{Namespace: DefaultNamespace, Name: dpfOperatorConfigName}
	existing := &unstructured.Unstructured{}
	existing.SetGroupVersionKind(DPFOperatorConfigGVK)
	err := r.Get(ctx, key, existing)
	if err == nil {
		if ts := existing.GetDeletionTimestamp(); ts != nil && !ts.IsZero() {
			if clearErr := r.unstickDPFOperatorConfig(ctx, existing); clearErr != nil {
				return clearErr
			}
			// Apiserver finishes delete asynchronously; reconcile requeues.
			return fmt.Errorf("DPFOperatorConfig %s still terminating after clearing finalizers", key.String())
		}
		return r.enableKamajiClusterManager(ctx, existing)
	}
	// Probe may claim the API is present (ReadyClusterProbe in tests) while
	// the apiserver still lacks the CRD — treat that as not-yet-installed.
	if meta.IsNoMatchError(err) {
		return nil
	}
	if !apierrors.IsNotFound(err) {
		return err
	}

	if createErr := r.Create(ctx, newLabDPFOperatorConfig()); createErr != nil {
		if meta.IsNoMatchError(createErr) || apierrors.IsNotFound(createErr) {
			return nil
		}
		return createErr
	}
	return nil
}

// enableKamajiClusterManager turns on the Kamaji controller when this
// manager owns a DPUCluster. Other spec fields stay as they are.
func (r *LifecycleManager) enableKamajiClusterManager(ctx context.Context, existing *unstructured.Unstructured) error {
	if r.DPUCluster == nil || !r.DPUCluster.Enabled {
		return nil
	}
	kamajiDisabled, kamajiFound, _ := unstructured.NestedBool(
		existing.Object, string(IntentSpec), "kamajiClusterManager", "disable",
	)
	staticDisabled, staticFound, _ := unstructured.NestedBool(
		existing.Object, string(IntentSpec), "staticClusterManager", "disable",
	)
	if kamajiFound && !kamajiDisabled && staticFound && staticDisabled {
		return nil
	}
	base := existing.DeepCopy()
	if err := unstructured.SetNestedField(
		existing.Object, false, string(IntentSpec), "kamajiClusterManager", "disable",
	); err != nil {
		return fmt.Errorf("set kamajiClusterManager.disable: %w", err)
	}
	if err := unstructured.SetNestedField(
		existing.Object, true, string(IntentSpec), "staticClusterManager", "disable",
	); err != nil {
		return fmt.Errorf("set staticClusterManager.disable: %w", err)
	}
	if err := r.Patch(ctx, existing, client.MergeFrom(base)); err != nil && !apierrors.IsNotFound(err) {
		return fmt.Errorf("enable Kamaji on DPFOperatorConfig: %w", err)
	}
	return nil
}

func (r *LifecycleManager) unstickDPFOperatorConfig(ctx context.Context, obj *unstructured.Unstructured) error {
	// Object already has deletionTimestamp. Clearing finalizers lets apiserver
	// finish the delete; LCM does not need (or have) delete RBAC.
	base := obj.DeepCopy()
	obj.SetFinalizers(nil)
	if err := r.Patch(ctx, obj, client.MergeFrom(base)); err != nil && !apierrors.IsNotFound(err) {
		return fmt.Errorf("clear DPFOperatorConfig finalizers: %w", err)
	}
	return nil
}

func newLabDPFOperatorConfig() *unstructured.Unstructured {
	u := &unstructured.Unstructured{Object: map[string]any{
		string(IntentSpec): map[string]any{
			"overrides": map[string]any{
				"argoCDNamespace": argoCDNamespaceLab,
			},
			"provisioningController": map[string]any{
				"dmsTimeout": int64(900),
				"installInterface": map[string]any{
					"installViaHostAgent": map[string]any{},
				},
			},
			"staticClusterManager": map[string]any{
				"disable": true,
			},
			// The default DPUCluster is Kamaji-backed, so the static manager stays off.
			"kamajiClusterManager": map[string]any{
				"disable": false,
			},
		},
	}}
	u.SetGroupVersionKind(DPFOperatorConfigGVK)
	u.SetName(dpfOperatorConfigName)
	u.SetNamespace(DefaultNamespace)
	u.SetLabels(map[string]string{
		"app.kubernetes.io/managed-by": "opi-nvidia-dpf-adapter",
	})
	return u
}
