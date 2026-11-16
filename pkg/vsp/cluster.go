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

package vsp

import (
	"context"
	"fmt"
	"strings"

	apierrors "k8s.io/apimachinery/pkg/api/errors"
	"k8s.io/apimachinery/pkg/apis/meta/v1/unstructured"
	"k8s.io/apimachinery/pkg/runtime/schema"
	"k8s.io/apimachinery/pkg/types"
	"sigs.k8s.io/controller-runtime/pkg/client"
)

// DPUGVK is the DPF provisioning object for one card.
var DPUGVK = schema.GroupVersionKind{
	Group: "provisioning.dpu.nvidia.com", Version: "v1alpha1", Kind: "DPU",
}

// ClusterCard reads the DPF DPU in this cluster.
type ClusterCard struct {
	Client client.Client
	// Serial, when set, selects the DPU whose spec.serialNumber matches.
	Serial string
}

func (c ClusterCard) Ready(ctx context.Context) (bool, error) {
	item, err := c.find(ctx)
	if err != nil || item == nil {
		return false, err
	}
	phase, _, _ := unstructured.NestedString(item.Object, "status", "phase")
	return phase == "Ready", nil
}

func (c ClusterCard) Locate(ctx context.Context) (string, string, error) {
	item, err := c.find(ctx)
	if err != nil {
		return "", "", err
	}
	if item == nil {
		return "", "", fmt.Errorf("no DPF DPU matches this card")
	}
	ns := item.GetNamespace()
	if ns == "" {
		ns = "dpf-operator-system"
	}
	return item.GetName(), ns, nil
}

func (c ClusterCard) find(ctx context.Context) (*unstructured.Unstructured, error) {
	if c.Client == nil {
		return nil, fmt.Errorf("no client")
	}
	list := &unstructured.UnstructuredList{}
	list.SetGroupVersionKind(schema.GroupVersionKind{
		Group: DPUGVK.Group, Version: DPUGVK.Version, Kind: DPUGVK.Kind + "List",
	})
	if err := c.Client.List(ctx, list); err != nil {
		if apierrors.IsNotFound(err) {
			return nil, nil
		}
		return nil, err
	}
	for i := range list.Items {
		item := &list.Items[i]
		serial, _, _ := unstructured.NestedString(item.Object, "spec", "serialNumber")
		if c.Serial != "" && !serialMatches(c.Serial, serial) {
			continue
		}
		return item, nil
	}
	return nil, nil
}

func serialMatches(identifier, serial string) bool {
	id := strings.ToLower(strings.TrimSpace(identifier))
	s := strings.ToLower(strings.TrimSpace(serial))
	if s == "" {
		return false
	}
	return id == s || strings.HasSuffix(id, "-"+s) || strings.Contains(id, s)
}

// NodeReady is true when name is absent from this cluster (the tenant node
// lives in the Kamaji cluster) or the node condition Ready is True.
func NodeReady(ctx context.Context, c client.Client, name string) (bool, error) {
	if c == nil || name == "" {
		return true, nil
	}
	node := &unstructured.Unstructured{}
	node.SetGroupVersionKind(schema.GroupVersionKind{Group: "", Version: "v1", Kind: "Node"})
	if err := c.Get(ctx, types.NamespacedName{Name: name}, node); err != nil {
		if apierrors.IsNotFound(err) {
			return true, nil
		}
		return false, err
	}
	conds, _, _ := unstructured.NestedSlice(node.Object, "status", "conditions")
	for _, raw := range conds {
		m, ok := raw.(map[string]any)
		if !ok || m["type"] != "Ready" {
			continue
		}
		return m["status"] == "True", nil
	}
	return false, nil
}

// KubeBridges server-side-applies the host VF DPUServiceInterface.
type KubeBridges struct {
	Client client.Client
}

func (k KubeBridges) Apply(ctx context.Context, dpuName, namespace string, vf int) error {
	obj := HostVFInterface(namespace, dpuName, vf)
	obj.SetManagedFields(nil)
	return k.Client.Apply(ctx,
		client.ApplyConfigurationFromUnstructured(obj),
		client.ForceOwnership,
		client.FieldOwner("opi-nvidia-vsp"),
	)
}

func (k KubeBridges) Delete(ctx context.Context, dpuName, namespace string, vf int) error {
	obj := HostVFInterface(namespace, dpuName, vf)
	if err := k.Client.Delete(ctx, obj); err != nil && !apierrors.IsNotFound(err) {
		return err
	}
	return nil
}
