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
	"fmt"
	"strings"
)

// Pinned Kamaji Helm settings (config/versions.yaml kamaji.helm). Used by H1
// EnsureKamaji. Distinct from the DPF InstallConfig pin.
const (
	KamajiNamespace    = "kamaji-system"
	KamajiChartName    = "kamaji"
	KamajiChartRepo    = "oci://ghcr.io/nvidia/charts/kamaji"
	KamajiChartVersion = "1.4.0"
	KamajiReleaseName  = "kamaji"
	KamajiImageRepo    = "ghcr.io/nvidia/kamaji"
	KamajiImageTag     = "v1.36.0-26.6.4"
	KamajiStorageClass = "local-path"
)

// DefaultKamajiInstallConfig returns the pinned Kamaji chart identity.
func DefaultKamajiInstallConfig() InstallConfig {
	return InstallConfig{
		Vendor:       VendorNVIDIA,
		Namespace:    KamajiNamespace,
		ChartName:    KamajiChartName,
		ChartRepo:    KamajiChartRepo,
		ChartVersion: KamajiChartVersion,
		ReleaseName:  KamajiReleaseName,
		ReleaseOwner: ReleaseOwner,
	}
}

// IsKamajiConfig reports whether cfg is the pinned Kamaji release identity.
func IsKamajiConfig(c InstallConfig) bool {
	return c.ReleaseName == KamajiReleaseName && c.Namespace == KamajiNamespace
}

// ValidateKamajiInstallConfig rejects anything that is not the Kamaji pin.
func ValidateKamajiInstallConfig(c InstallConfig) error {
	if !KnownVendor(c.Vendor) {
		return fmt.Errorf("vendor is not approved")
	}
	if c.Namespace != KamajiNamespace {
		return fmt.Errorf("namespace is not the pinned kamaji namespace")
	}
	if c.ReleaseOwner != ReleaseOwner {
		return fmt.Errorf("release owner is not this adapter")
	}
	if len(c.HelmArgs) != 0 {
		return fmt.Errorf("helm execution arguments are not allowed")
	}
	if c.ChartName != KamajiChartName || c.ChartRepo != KamajiChartRepo ||
		c.ChartVersion != KamajiChartVersion || c.ReleaseName != KamajiReleaseName {
		return fmt.Errorf("helm chart settings are not the pinned kamaji defaults")
	}
	if !strings.HasPrefix(c.ChartRepo, "oci://") {
		return fmt.Errorf("kamaji chart repo must be an oci:// URL")
	}
	return nil
}

// KamajiHelmValues is the lab single-node values blob from lab-install-kamaji.sh.
func KamajiHelmValues(storageClass string) map[string]any {
	sc := strings.TrimSpace(storageClass)
	if sc == "" {
		sc = KamajiStorageClass
	}
	return map[string]any{
		"replicas":  1,
		"resources": nil,
		"image": map[string]any{
			"repository": KamajiImageRepo,
			"tag":        KamajiImageTag,
			"pullPolicy": "Always",
		},
		"affinity": map[string]any{
			"nodeAffinity": map[string]any{
				"requiredDuringSchedulingIgnoredDuringExecution": map[string]any{
					"nodeSelectorTerms": []any{
						map[string]any{
							"matchExpressions": []any{
								map[string]any{
									"key":      "node-role.kubernetes.io/master",
									"operator": "Exists",
								},
							},
						},
						map[string]any{
							"matchExpressions": []any{
								map[string]any{
									"key":      "node-role.kubernetes.io/control-plane",
									"operator": "Exists",
								},
							},
						},
					},
				},
			},
		},
		"tolerations": []any{
			map[string]any{
				"key":      "node-role.kubernetes.io/master",
				"operator": "Exists",
				"effect":   "NoSchedule",
			},
			map[string]any{
				"key":      "node-role.kubernetes.io/control-plane",
				"operator": "Exists",
				"effect":   "NoSchedule",
			},
		},
		"kamaji-etcd": map[string]any{
			"selfSignedCertificates": map[string]any{"enabled": true},
			"certManager":            map[string]any{"enabled": false},
			"persistentVolumeClaim":  map[string]any{"storageClassName": sc},
			"affinity": map[string]any{
				"nodeAffinity": map[string]any{
					"requiredDuringSchedulingIgnoredDuringExecution": map[string]any{
						"nodeSelectorTerms": []any{
							map[string]any{
								"matchExpressions": []any{
									map[string]any{
										"key":      "node-role.kubernetes.io/master",
										"operator": "Exists",
									},
								},
							},
							map[string]any{
								"matchExpressions": []any{
									map[string]any{
										"key":      "node-role.kubernetes.io/control-plane",
										"operator": "Exists",
									},
								},
							},
						},
					},
				},
			},
			"tolerations": []any{
				map[string]any{
					"key":      "node-role.kubernetes.io/master",
					"operator": "Exists",
					"effect":   "NoSchedule",
				},
				map[string]any{
					"key":      "node-role.kubernetes.io/control-plane",
					"operator": "Exists",
					"effect":   "NoSchedule",
				},
			},
			"jobs": map[string]any{
				"cfssl": map[string]any{
					"tag": "v1.6.5@sha256:c9018c2ddf0b1f8dbef166057cc751d1becd5c3b0b7014cb9fe06972f725106f",
				},
			},
			"datastore": map[string]any{
				"enabled": true,
				"annotations": map[string]any{
					"helm.sh/resource-policy": "keep",
				},
				"name": "default",
			},
		},
	}
}
