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
	"fmt"
	"testing"

	"k8s.io/apimachinery/pkg/apis/meta/v1/unstructured"
)

func TestNewVendorProviderNVIDIASpec(t *testing.T) {
	obj := newVendorProviderNVIDIASpec()
	if obj.GetName() != vendorProviderNVIDIAName {
		t.Fatalf("name=%q", obj.GetName())
	}
	if obj.GroupVersionKind() != VendorProviderGVK {
		t.Fatalf("gvk=%v", obj.GroupVersionKind())
	}
	vendor, _, _ := unstructured.NestedString(obj.Object, "spec", "vendor")
	if vendor != vendorProviderNVIDIAName {
		t.Fatalf("vendor=%q", vendor)
	}
	caps, _, _ := unstructured.NestedStringSlice(obj.Object, "spec", "capabilities")
	if len(caps) != 2 || caps[0] != "lifecycle" || caps[1] != "translate" {
		t.Fatalf("capabilities=%v", caps)
	}
	det, _, _ := unstructured.NestedMap(obj.Object, "spec", "detection")
	if det["pciVendorID"] != "15b3" || det["productName"] != "BlueField-3" || det["platformName"] != "nvidia-bluefield" {
		t.Fatalf("detection=%v", det)
	}
	ids, _ := det["pciDeviceIDs"].([]any)
	if len(ids) != 2 || ids[0] != "a2dc" || ids[1] != "a2dd" {
		t.Fatalf("pciDeviceIDs=%v", ids)
	}
	ex, _ := det["excludePCIDeviceIDs"].([]any)
	if len(ex) != 1 || ex[0] != "c2d3" {
		t.Fatalf("exclude=%v", ex)
	}
}

func TestSetVendorProviderAvailable(t *testing.T) {
	obj := newVendorProviderNVIDIASpec()
	setVendorProviderAvailable(obj, true, "Running", "ok")
	conds, _, _ := unstructured.NestedSlice(obj.Object, "status", "conditions")
	if len(conds) != 1 {
		t.Fatalf("conditions=%v", conds)
	}
	m := conds[0].(map[string]interface{})
	if m["type"] != vendorProviderAvailable || m["status"] != "True" || m["reason"] != "Running" {
		t.Fatalf("condition=%v", m)
	}
	setVendorProviderAvailable(obj, false, "Degraded", "down")
	conds, _, _ = unstructured.NestedSlice(obj.Object, "status", "conditions")
	if len(conds) != 1 {
		t.Fatalf("want replace not append: %v", conds)
	}
	m = conds[0].(map[string]interface{})
	if m["status"] != "False" || m["reason"] != "Degraded" {
		t.Fatalf("condition=%v", m)
	}
}

func TestVendorProviderAPIUnavailable(t *testing.T) {
	cases := []struct {
		err  error
		want bool
	}{
		{nil, false},
		{fmt.Errorf("no kind is registered for VendorProvider"), true},
		{fmt.Errorf("no matches for kind \"VendorProvider\" in version \"v1\""), true},
		{fmt.Errorf("connection refused"), false},
	}
	for _, tc := range cases {
		if got := vendorProviderAPIUnavailable(tc.err); got != tc.want {
			t.Fatalf("err=%v got=%v want=%v", tc.err, got, tc.want)
		}
	}
}

func TestEnsureVendorProviderNVIDIANilClient(t *testing.T) {
	if err := EnsureVendorProviderNVIDIA(context.Background(), nil); err == nil {
		t.Fatal("expected error for nil client")
	}
}
