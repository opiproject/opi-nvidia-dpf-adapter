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
	"strconv"
	"strings"

	apierrors "k8s.io/apimachinery/pkg/api/errors"
	"k8s.io/apimachinery/pkg/apis/meta/v1/unstructured"
	"k8s.io/apimachinery/pkg/runtime/schema"
	"sigs.k8s.io/controller-runtime/pkg/client"
)

// NetdevOnHost reports whether the VF PCI device still has a netdev in the
// host network namespace. A pod that holds the VF moves that netdev out, so
// the directory is empty or absent.
func NetdevOnHost(root, pci string) bool {
	if root == "" {
		root = "/sys"
	}
	entries, err := os.ReadDir(filepath.Join(root, "bus", "pci", "devices", pci, "net"))
	return err == nil && len(entries) > 0
}

// ReconcileOrphanVFs deletes host-VF interfaces whose netdev is back in the
// host network namespace. The CNI does not replay CreateBridgePort after a
// VSP restart, so this runs once when the VSP starts.
func ReconcileOrphanVFs(ctx context.Context, c client.Client, root string, pool VFPool) error {
	if c == nil {
		return nil
	}
	list := &unstructured.UnstructuredList{}
	list.SetGroupVersionKind(schema.GroupVersionKind{
		Group: DPUServiceInterfaceGVK.Group, Version: DPUServiceInterfaceGVK.Version,
		Kind: DPUServiceInterfaceGVK.Kind + "List",
	})
	if err := c.List(ctx, list, client.MatchingLabels{"opi.nvidia.com/host-vf": "true"}); err != nil {
		if apierrors.IsNotFound(err) {
			return nil
		}
		return err
	}
	for i := range list.Items {
		item := &list.Items[i]
		vf := vfIndex(item.GetLabels()["vf"])
		if vf <= 0 {
			continue
		}
		pci, ok := pool.Contains(vf)
		if !ok || !NetdevOnHost(root, pci) {
			continue
		}
		if err := c.Delete(ctx, item); err != nil && !apierrors.IsNotFound(err) {
			return err
		}
	}
	return nil
}

func vfIndex(label string) int {
	n, err := strconv.Atoi(strings.TrimPrefix(label, "pf0vf"))
	if err != nil {
		return 0
	}
	return n
}
