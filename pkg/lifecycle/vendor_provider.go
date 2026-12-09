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
	"strings"

	apierrors "k8s.io/apimachinery/pkg/api/errors"
	"k8s.io/apimachinery/pkg/api/meta"
	metav1 "k8s.io/apimachinery/pkg/apis/meta/v1"
	"k8s.io/apimachinery/pkg/apis/meta/v1/unstructured"
	"k8s.io/apimachinery/pkg/runtime/schema"
	"k8s.io/apimachinery/pkg/types"
	"sigs.k8s.io/controller-runtime/pkg/client"
)

// VendorProviderGVK is the OPI SPI object (CRD owned by dpu-operator).
var VendorProviderGVK = schema.GroupVersionKind{
	Group:   opiConfigGroup,
	Version: "v1",
	Kind:    "VendorProvider",
}

const (
	vendorProviderNVIDIAName = "nvidia"
	vendorProviderAvailable  = "Available"
)

// vendorProviderAPIUnavailable is true when the VendorProvider API is missing
// (CRD not installed yet) or the client scheme cannot talk to it (unit tests).
// Companion may start before dpu-operator SPI CRDs; never fail LCM for that.
func vendorProviderAPIUnavailable(err error) bool {
	if err == nil {
		return false
	}
	if meta.IsNoMatchError(err) || apierrors.IsNotFound(err) {
		return true
	}
	msg := err.Error()
	return strings.Contains(msg, "no kind is registered") ||
		strings.Contains(msg, "no matches for kind") ||
		strings.Contains(msg, "could not find the requested resource") ||
		strings.Contains(msg, "no matches for")
}

// EnsureVendorProviderNVIDIA creates or updates VendorProvider/nvidia with
// Available=True so dpu-operator can gate DpuOperatorConfig.spec.vendor=nvidia.
// Returns nil when the CRD is not installed yet (companion can start first).
func EnsureVendorProviderNVIDIA(ctx context.Context, c client.Client) error {
	if c == nil {
		return fmt.Errorf("no client")
	}
	obj := &unstructured.Unstructured{}
	obj.SetGroupVersionKind(VendorProviderGVK)
	key := types.NamespacedName{Name: vendorProviderNVIDIAName}
	err := c.Get(ctx, key, obj)
	if apierrors.IsNotFound(err) {
		created := newVendorProviderNVIDIASpec()
		if createErr := c.Create(ctx, created); createErr != nil {
			if vendorProviderAPIUnavailable(createErr) {
				return nil
			}
			return createErr
		}
		setVendorProviderAvailable(created, true, "Running",
			"opi-nvidia-dpf-adapter is serving NVIDIA lifecycle and translate")
		if statusErr := c.Status().Update(ctx, created); statusErr != nil {
			_ = c.Update(ctx, created)
		}
		return nil
	}
	if err != nil {
		if vendorProviderAPIUnavailable(err) {
			return nil
		}
		return err
	}
	_ = unstructured.SetNestedStringSlice(
		obj.Object, []string{"lifecycle", "translate"}, string(IntentSpec), "capabilities",
	)
	_ = unstructured.SetNestedField(obj.Object, vendorProviderNVIDIAName, string(IntentSpec), "vendor")
	_ = unstructured.SetNestedField(obj.Object, "", string(IntentSpec), "endpoint")
	_ = unstructured.SetNestedMap(obj.Object, nvidiaDetection(), string(IntentSpec), "detection")
	if err := c.Update(ctx, obj); err != nil {
		if vendorProviderAPIUnavailable(err) {
			return nil
		}
		return err
	}
	setVendorProviderAvailable(obj, true, "Running",
		"opi-nvidia-dpf-adapter is serving NVIDIA lifecycle and translate")
	if err := c.Status().Update(ctx, obj); err != nil {
		if updateErr := c.Update(ctx, obj); updateErr != nil && !vendorProviderAPIUnavailable(updateErr) {
			return updateErr
		}
	}
	return nil
}

func newVendorProviderNVIDIASpec() *unstructured.Unstructured {
	obj := &unstructured.Unstructured{}
	obj.SetGroupVersionKind(VendorProviderGVK)
	obj.SetName(vendorProviderNVIDIAName)
	_ = unstructured.SetNestedField(obj.Object, vendorProviderNVIDIAName, string(IntentSpec), "vendor")
	_ = unstructured.SetNestedStringSlice(
		obj.Object, []string{"lifecycle", "translate"}, string(IntentSpec), "capabilities",
	)
	_ = unstructured.SetNestedField(obj.Object, "", string(IntentSpec), "endpoint")
	_ = unstructured.SetNestedMap(obj.Object, nvidiaDetection(), string(IntentSpec), "detection")
	return obj
}

// nvidiaDetection is the host-side BlueField-3 PCI identity the daemon
// reads from VendorProvider.spec.detection. productName stays BlueField-3
// so the existing FieldMapping when-clause matches the CR the daemon creates.
func nvidiaDetection() map[string]any {
	return map[string]any{
		"pciVendorID":         "15b3",
		"pciDeviceIDs":        []any{"a2dc", "a2dd"},
		"excludePCIDeviceIDs": []any{"c2d3"},
		"productName":         "BlueField-3",
		"platformName":        "nvidia-bluefield",
	}
}

func setVendorProviderAvailable(obj *unstructured.Unstructured, available bool, reason, message string) {
	status := string(metav1.ConditionTrue)
	if !available {
		status = string(metav1.ConditionFalse)
	}
	conds, _, _ := unstructured.NestedSlice(obj.Object, statusKey, "conditions")
	now := metav1.Now().UTC().Format("2006-01-02T15:04:05Z")
	entry := map[string]any{
		"type":               vendorProviderAvailable,
		statusKey:            status,
		"reason":             reason,
		"message":            message,
		"lastTransitionTime": now,
	}
	found := false
	for i := range conds {
		m, ok := conds[i].(map[string]any)
		if !ok {
			continue
		}
		if m["type"] == vendorProviderAvailable {
			conds[i] = entry
			found = true
			break
		}
	}
	if !found {
		conds = append(conds, entry)
	}
	_ = unstructured.SetNestedSlice(obj.Object, conds, statusKey, "conditions")
}
