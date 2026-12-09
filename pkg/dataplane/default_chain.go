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
	"cmp"
	"context"
	"fmt"
	"maps"
	"slices"
	"strconv"
	"strings"

	apierrors "k8s.io/apimachinery/pkg/api/errors"
	"k8s.io/apimachinery/pkg/apis/meta/v1/unstructured"
	"k8s.io/apimachinery/pkg/runtime/schema"
	"k8s.io/apimachinery/pkg/types"
	ctrl "sigs.k8s.io/controller-runtime"
	"sigs.k8s.io/controller-runtime/pkg/client"
	"sigs.k8s.io/controller-runtime/pkg/handler"
	"sigs.k8s.io/controller-runtime/pkg/reconcile"
)

const fieldOwner = "opi-nvidia-dpf-adapter"

var (
	dpuGVK = schema.GroupVersionKind{Group: "provisioning.dpu.nvidia.com", Version: "v1alpha1", Kind: "DPU"}
	ifcGVK = schema.GroupVersionKind{Group: "svc.dpu.nvidia.com", Version: "v1alpha1", Kind: "DPUServiceInterface"}
	chnGVK = schema.GroupVersionKind{Group: "svc.dpu.nvidia.com", Version: "v1alpha1", Kind: "DPUServiceChain"}
	sfcGVK = schema.GroupVersionKind{Group: "config.openshift.io", Version: "v1", Kind: "ServiceFunctionChain"}
)

// DefaultChainReconciler keeps opi-default-<dpu> and a physical p0
// interface while no ServiceFunctionChain holds the node. One chain port
// matches one interface, so the switch lists each host VF plus p0.
type DefaultChainReconciler struct {
	client.Client
}

func (r *DefaultChainReconciler) Reconcile(ctx context.Context, req ctrl.Request) (ctrl.Result, error) {
	dpu := &unstructured.Unstructured{}
	dpu.SetGroupVersionKind(dpuGVK)
	if err := r.Get(ctx, req.NamespacedName, dpu); err != nil {
		if apierrors.IsNotFound(err) {
			return ctrl.Result{}, r.deleteDefault(ctx, req.Namespace, req.Name)
		}
		return ctrl.Result{}, err
	}
	phase, _, _ := unstructured.NestedString(dpu.Object, "status", "phase")
	if phase != "Ready" {
		return ctrl.Result{}, nil
	}
	host, _, _ := unstructured.NestedString(dpu.Object, "spec", "dpuNodeName")
	held, err := r.heldBySFC(ctx, dpu.GetName(), host)
	if err != nil {
		return ctrl.Result{}, err
	}
	if held {
		return ctrl.Result{}, r.deleteDefault(ctx, dpu.GetNamespace(), dpu.GetName())
	}
	uplink := UplinkInterface(dpu.GetNamespace(), dpu.GetName())
	if err := applyUnstructured(ctx, r.Client, uplink); err != nil {
		return ctrl.Result{}, err
	}
	vfs, err := r.hostVFPorts(ctx, dpu.GetNamespace(), dpu.GetName())
	if err != nil {
		return ctrl.Result{}, err
	}
	switches, ok := Stitch(vfs, nil, TemplateLabels(uplink))
	if !ok {
		return ctrl.Result{}, nil
	}
	return ctrl.Result{}, applyUnstructured(ctx, r.Client, DefaultChain(dpu.GetNamespace(), dpu.GetName(), switches))
}

func (r *DefaultChainReconciler) heldBySFC(ctx context.Context, dpuName, hostNode string) (bool, error) {
	list := &unstructured.UnstructuredList{}
	list.SetGroupVersionKind(schema.GroupVersionKind{
		Group: sfcGVK.Group, Version: sfcGVK.Version, Kind: sfcGVK.Kind + "List",
	})
	if err := r.List(ctx, list); err != nil {
		if apierrors.IsNotFound(err) {
			return false, nil
		}
		return false, err
	}
	for i := range list.Items {
		item := &list.Items[i]
		if ts := item.GetDeletionTimestamp(); ts != nil && !ts.IsZero() {
			continue
		}
		sel, _, _ := unstructured.NestedStringMap(item.Object, "spec", "nodeSelector")
		host := sel["kubernetes.io/hostname"]
		if host == "" || host == hostNode || host == dpuName {
			return true, nil
		}
	}
	return false, nil
}

func (r *DefaultChainReconciler) hostVFPorts(ctx context.Context, namespace, dpu string) ([]PortLabel, error) {
	list := &unstructured.UnstructuredList{}
	list.SetGroupVersionKind(schema.GroupVersionKind{
		Group: ifcGVK.Group, Version: ifcGVK.Version, Kind: ifcGVK.Kind + "List",
	})
	if err := r.List(ctx, list,
		client.InNamespace(namespace),
		client.MatchingLabels{"opi.nvidia.com/host-vf": "true", "opi.nvidia.com/dpu": sanitize(dpu)},
	); err != nil {
		if apierrors.IsNotFound(err) {
			return nil, nil
		}
		return nil, err
	}
	type labeled struct {
		idx   int
		label PortLabel
	}
	var rows []labeled
	for i := range list.Items {
		labels := TemplateLabels(&list.Items[i])
		if len(labels) == 0 {
			continue
		}
		n, _ := strconv.Atoi(strings.TrimPrefix(labels["vf"], "pf0vf"))
		rows = append(rows, labeled{idx: n, label: labels})
	}
	slices.SortFunc(rows, func(a, b labeled) int { return cmp.Compare(a.idx, b.idx) })
	out := make([]PortLabel, 0, len(rows))
	for _, row := range rows {
		out = append(out, row.label)
	}
	return out, nil
}

func (r *DefaultChainReconciler) deleteDefault(ctx context.Context, namespace, dpu string) error {
	obj := DefaultChain(namespace, dpu, nil)
	if err := r.Delete(ctx, obj); err != nil && !apierrors.IsNotFound(err) {
		return err
	}
	return nil
}

func (r *DefaultChainReconciler) SetupWithManager(mgr ctrl.Manager) error {
	dpu := &unstructured.Unstructured{}
	dpu.SetGroupVersionKind(dpuGVK)
	ifc := &unstructured.Unstructured{}
	ifc.SetGroupVersionKind(ifcGVK)
	sfc := &unstructured.Unstructured{}
	sfc.SetGroupVersionKind(sfcGVK)
	return ctrl.NewControllerManagedBy(mgr).
		For(dpu).
		Named("default-chain").
		Watches(ifc, handler.EnqueueRequestsFromMapFunc(enqueueDPUFromInterface)).
		Watches(sfc, handler.EnqueueRequestsFromMapFunc(r.enqueueAllDPUs)).
		Complete(r)
}

func enqueueDPUFromInterface(_ context.Context, obj client.Object) []reconcile.Request {
	name := obj.GetAnnotations()["opi.nvidia.com/dpu-name"]
	if name == "" {
		name = obj.GetLabels()["opi.nvidia.com/dpu"]
	}
	if name == "" {
		return nil
	}
	return []reconcile.Request{{NamespacedName: types.NamespacedName{Namespace: obj.GetNamespace(), Name: name}}}
}

func (r *DefaultChainReconciler) enqueueAllDPUs(ctx context.Context, _ client.Object) []reconcile.Request {
	list := &unstructured.UnstructuredList{}
	list.SetGroupVersionKind(schema.GroupVersionKind{
		Group: dpuGVK.Group, Version: dpuGVK.Version, Kind: dpuGVK.Kind + "List",
	})
	if err := r.List(ctx, list); err != nil {
		return nil
	}
	out := make([]reconcile.Request, 0, len(list.Items))
	for i := range list.Items {
		item := &list.Items[i]
		out = append(out, reconcile.Request{NamespacedName: types.NamespacedName{
			Namespace: item.GetNamespace(), Name: item.GetName(),
		}})
	}
	return out
}

// UplinkInterface is the physical p0 DPUServiceInterface for one DPU.
func UplinkInterface(namespace, dpu string) *unstructured.Unstructured {
	sane := sanitize(dpu)
	labels := map[string]string{
		"opi.nvidia.com/uplink": "p0",
		"opi.nvidia.com/dpu":    sane,
	}
	obj := &unstructured.Unstructured{Object: map[string]any{}}
	obj.SetGroupVersionKind(ifcGVK)
	obj.SetNamespace(namespace)
	obj.SetName("opi-" + sane + "-p0")
	obj.SetLabels(labels)
	obj.SetAnnotations(map[string]string{"opi.nvidia.com/dpu-name": dpu})
	_ = unstructured.SetNestedMap(obj.Object, map[string]any{
		"spec": map[string]any{
			"template": map[string]any{
				"metadata": map[string]any{"labels": stringMap(labels)},
				"spec": map[string]any{
					"interfaceType": "physical",
					"node":          dpu,
					"physical":      map[string]any{"interfaceName": "p0"},
				},
			},
		},
	}, "spec", "template")
	return obj
}

// DefaultChain is opi-default-<dpu>. switches may be nil when the object
// is only a delete handle.
func DefaultChain(namespace, dpu string, switches []any) *unstructured.Unstructured {
	sane := sanitize(dpu)
	obj := &unstructured.Unstructured{Object: map[string]any{}}
	obj.SetGroupVersionKind(chnGVK)
	obj.SetNamespace(namespace)
	obj.SetName("opi-default-" + sane)
	obj.SetLabels(map[string]string{
		"opi.nvidia.com/default-chain": "true",
		"opi.nvidia.com/dpu":           sane,
	})
	if switches == nil {
		return obj
	}
	_ = unstructured.SetNestedMap(obj.Object, map[string]any{
		"spec": map[string]any{
			"template": map[string]any{
				"spec": map[string]any{},
			},
		},
	}, "spec", "template")
	_ = unstructured.SetNestedSlice(obj.Object, switches, "spec", "template", "spec", "template", "spec", "switches")
	return obj
}

// TemplateLabels reads the labels DPF copies onto the projected interface.
// Prefer the nested DPF shape (spec.template.spec.template.metadata.labels);
// fall back to the flatter spec.template.metadata.labels some writers use.
func TemplateLabels(obj *unstructured.Unstructured) PortLabel {
	raw, _, _ := unstructured.NestedStringMap(obj.Object, "spec", "template", "spec", "template", "metadata", "labels")
	if len(raw) == 0 {
		raw, _, _ = unstructured.NestedStringMap(obj.Object, "spec", "template", "metadata", "labels")
	}
	if len(raw) == 0 {
		return nil
	}
	out := PortLabel{}
	maps.Copy(out, raw)
	return out
}

func applyUnstructured(ctx context.Context, c client.Client, obj *unstructured.Unstructured) error {
	obj.SetManagedFields(nil)
	if err := c.Apply(
		ctx,
		client.ApplyConfigurationFromUnstructured(obj),
		client.ForceOwnership,
		client.FieldOwner(fieldOwner),
	); err != nil {
		return fmt.Errorf("apply %s/%s: %w", obj.GetKind(), obj.GetName(), err)
	}
	return nil
}

func stringMap(in map[string]string) map[string]any {
	out := make(map[string]any, len(in))
	for k, v := range in {
		out[k] = v
	}
	return out
}

func sanitize(s string) string {
	s = strings.ToLower(s)
	var b strings.Builder
	for _, r := range s {
		if (r >= 'a' && r <= 'z') || (r >= '0' && r <= '9') || r == '-' {
			b.WriteRune(r)
		} else {
			b.WriteByte('-')
		}
	}
	return strings.Trim(b.String(), "-")
}
