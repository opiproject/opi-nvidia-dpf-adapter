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

package translation

import (
	"context"
	"time"

	apierrors "k8s.io/apimachinery/pkg/api/errors"
	"k8s.io/apimachinery/pkg/apis/meta/v1/unstructured"
	"k8s.io/apimachinery/pkg/runtime/schema"
	"k8s.io/apimachinery/pkg/types"
	"sigs.k8s.io/controller-runtime/pkg/client"
	"sigs.k8s.io/controller-runtime/pkg/handler"
	logf "sigs.k8s.io/controller-runtime/pkg/log"
	"sigs.k8s.io/controller-runtime/pkg/reconcile"

	"github.com/sknrao/opi-nvidia-dpf-adapter/pkg/dataplane"
)

// chainStitchRequeue is how long to wait when host VFs or p0 are not ready
// for Stitch. The SFC mapping leaves a NF-only switch until then.
const chainStitchRequeue = 15 * time.Second

// overlayChain replaces the mapping's per-function switches with the
// stitched graph when this cluster has one Ready DPU, its host VFs, and
// p0. The same field owner writes the result. A stitch that is not ready
// leaves the mapping switches in place and returns a requeue delay.
func (r *Reconciler) overlayChain(ctx context.Context, src *unstructured.Unstructured, emitted []*unstructured.Unstructured) time.Duration {
	if r.Spec == nil || r.Spec.Metadata.Name != "servicefunctionchain" {
		return 0
	}
	log := logf.FromContext(ctx)
	dpu := r.chooseDPU(ctx, src)
	if dpu == nil {
		log.Info("chain stitch skipped", "reason", "no single Ready DPU")
		return chainStitchRequeue
	}
	for _, obj := range emitted {
		if obj.GetKind() != "DPUServiceInterface" {
			continue
		}
		_ = unstructured.SetNestedField(obj.Object, dpu.GetName(), "spec", "template", "spec", "template", "spec", "node")
	}
	var chain *unstructured.Unstructured
	for _, obj := range emitted {
		if obj.GetKind() == "DPUServiceChain" {
			chain = obj
			break
		}
	}
	if chain == nil {
		return 0
	}
	vfs, uplink, err := r.stitchPorts(ctx, dpu)
	if err != nil {
		log.Info("chain stitch skipped", "error", err.Error())
		return chainStitchRequeue
	}
	fns := chartFunctions(src)
	switches, ok := dataplane.Stitch(vfs, fns, uplink)
	if !ok {
		log.Info("chain stitch skipped",
			"reason", "Stitch returned ok=false",
			"hostVFs", len(vfs),
			"functions", len(fns),
			"uplinkLabels", len(uplink),
			"dpu", dpu.GetName(),
		)
		return chainStitchRequeue
	}
	if err := unstructured.SetNestedSlice(chain.Object, switches, "spec", "template", "spec", "template", "spec", "switches"); err != nil {
		log.Info("chain stitch skipped", "error", err.Error())
		return chainStitchRequeue
	}
	log.Info("chain stitch applied", "hostVFs", len(vfs), "functions", len(fns), "switches", len(switches))
	return 0
}

// enqueueSFCsForHostInterface requeues every ServiceFunctionChain when a
// host-VF or p0 interface changes so overlayChain can stitch.
func (r *Reconciler) enqueueSFCsForHostInterface(ctx context.Context, obj client.Object) []reconcile.Request {
	if r.Spec == nil || r.Spec.Metadata.Name != "servicefunctionchain" {
		return nil
	}
	labels := obj.GetLabels()
	if labels["opi.nvidia.com/host-vf"] != "true" && labels["opi.nvidia.com/uplink"] != "p0" {
		return nil
	}
	list := &unstructured.UnstructuredList{}
	list.SetGroupVersionKind(schema.GroupVersionKind{
		Group: r.Spec.Source.Group, Version: r.Spec.Source.Version, Kind: r.Spec.Source.Kind + "List",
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

// yieldDefaultChain removes opi-default-<dpu> after the service chain
// object has been applied, so the two chains overlap for one write and
// then only the service chain remains.
func (r *Reconciler) yieldDefaultChain(ctx context.Context, src *unstructured.Unstructured) error {
	if r.Spec == nil || r.Spec.Metadata.Name != "servicefunctionchain" {
		return nil
	}
	dpu := r.chooseDPU(ctx, src)
	if dpu == nil {
		return nil
	}
	obj := dataplane.DefaultChain(dpu.GetNamespace(), dpu.GetName(), nil)
	if err := r.Delete(ctx, obj); err != nil && !apierrors.IsNotFound(err) {
		return err
	}
	return nil
}

func (r *Reconciler) chooseDPU(ctx context.Context, src *unstructured.Unstructured) *unstructured.Unstructured {
	list := &unstructured.UnstructuredList{}
	list.SetGroupVersionKind(schema.GroupVersionKind{
		Group: "provisioning.dpu.nvidia.com", Version: "v1alpha1", Kind: "DPUList",
	})
	if err := r.List(ctx, list); err != nil {
		return nil
	}
	sel, _, _ := unstructured.NestedStringMap(src.Object, "spec", "nodeSelector")
	host := sel["kubernetes.io/hostname"]
	var ready []unstructured.Unstructured
	for i := range list.Items {
		item := list.Items[i]
		phase, _, _ := unstructured.NestedString(item.Object, "status", "phase")
		if phase != "Ready" {
			continue
		}
		node, _, _ := unstructured.NestedString(item.Object, "spec", "dpuNodeName")
		if host != "" && host != node && host != item.GetName() {
			continue
		}
		ready = append(ready, item)
	}
	if len(ready) != 1 {
		return nil
	}
	return &ready[0]
}

func (r *Reconciler) stitchPorts(ctx context.Context, dpu *unstructured.Unstructured) ([]dataplane.PortLabel, dataplane.PortLabel, error) {
	list := &unstructured.UnstructuredList{}
	list.SetGroupVersionKind(schema.GroupVersionKind{
		Group: "svc.dpu.nvidia.com", Version: "v1alpha1", Kind: "DPUServiceInterfaceList",
	})
	if err := r.List(ctx, list, client.InNamespace(dpu.GetNamespace())); err != nil {
		return nil, nil, err
	}
	var vfs []dataplane.PortLabel
	var uplink dataplane.PortLabel
	for i := range list.Items {
		item := &list.Items[i]
		labels := item.GetLabels()
		if labels["opi.nvidia.com/dpu"] == "" {
			continue
		}
		got := dataplane.TemplateLabels(item)
		if labels["opi.nvidia.com/uplink"] == "p0" {
			uplink = got
			continue
		}
		if labels["opi.nvidia.com/host-vf"] == "true" {
			vfs = append(vfs, got)
		}
	}
	return vfs, uplink, nil
}

func chartFunctions(src *unstructured.Unstructured) []string {
	raw, _, _ := unstructured.NestedSlice(src.Object, "spec", "networkFunctions")
	var names []string
	for _, item := range raw {
		m, ok := item.(map[string]any)
		if !ok {
			continue
		}
		if _, ok := m["chart"]; !ok {
			continue
		}
		name, _ := m["name"].(string)
		if name != "" {
			names = append(names, name)
		}
	}
	return names
}
