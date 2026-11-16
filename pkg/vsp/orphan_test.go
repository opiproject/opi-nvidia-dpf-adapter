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
	"os"
	"path/filepath"
	"runtime"
	"testing"

	metav1 "k8s.io/apimachinery/pkg/apis/meta/v1"
	"k8s.io/apimachinery/pkg/apis/meta/v1/unstructured"
	kruntime "k8s.io/apimachinery/pkg/runtime"
	"sigs.k8s.io/controller-runtime/pkg/client"
	"sigs.k8s.io/controller-runtime/pkg/client/fake"
)

func TestReconcileOrphanVFsDeletesOnlyHostNetdev(t *testing.T) {
	if runtime.GOOS == "windows" {
		t.Skip("PCI sysfs names contain ':'")
	}
	root := t.TempDir()
	held := "0000:0d:01.1"
	free := "0000:0d:01.2"
	if err := os.MkdirAll(filepath.Join(root, "bus", "pci", "devices", free, "net", "enp0"), 0o755); err != nil {
		t.Fatal(err)
	}
	if err := os.MkdirAll(filepath.Join(root, "bus", "pci", "devices", held, "net"), 0o755); err != nil {
		t.Fatal(err)
	}

	scheme := kruntime.NewScheme()
	scheme.AddKnownTypeWithName(DPUServiceInterfaceGVK, &unstructured.Unstructured{})
	scheme.AddKnownTypeWithName(DPUServiceInterfaceGVK.GroupVersion().WithKind(DPUServiceInterfaceGVK.Kind+"List"), &unstructured.UnstructuredList{})
	metav1.AddToGroupVersion(scheme, DPUServiceInterfaceGVK.GroupVersion())
	heldObj := HostVFInterface("dpf-operator-system", "dh5-bluefield-3", 1)
	freeObj := HostVFInterface("dpf-operator-system", "dh5-bluefield-3", 2)
	cl := fake.NewClientBuilder().WithScheme(scheme).WithObjects(heldObj, freeObj).Build()
	pool := VFPool{VFs: []VF{{Index: 1, PCI: held}, {Index: 2, PCI: free}}}

	if err := ReconcileOrphanVFs(context.Background(), cl, root, pool); err != nil {
		t.Fatal(err)
	}
	if err := cl.Get(context.Background(), client.ObjectKeyFromObject(heldObj), heldObj); err != nil {
		t.Fatal("interface for a VF held by a pod must stay:", err)
	}
	if err := cl.Get(context.Background(), client.ObjectKeyFromObject(freeObj), freeObj); err == nil {
		t.Fatal("interface whose netdev is back on the host must be deleted")
	}
}

func TestNetdevOnHost(t *testing.T) {
	if runtime.GOOS == "windows" {
		t.Skip("PCI sysfs names contain ':'")
	}
	root := t.TempDir()
	pci := "0000:0d:01.2"
	if NetdevOnHost(root, pci) {
		t.Fatal("missing sysfs must not look held by the host")
	}
	if err := os.MkdirAll(filepath.Join(root, "bus", "pci", "devices", pci, "net", "eth0"), 0o755); err != nil {
		t.Fatal(err)
	}
	if !NetdevOnHost(root, pci) {
		t.Fatal("a netdev directory means the VF is in the host netns")
	}
}
