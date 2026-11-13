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

// Package discovery is the NVIDIA Vendor-Specific Plugin hardware path.
//
// The translation engine in this companion repo does not talk gRPC. It
// reads OPI DataProcessingUnit annotations. This package is the missing
// link: enumerate BlueField hardware, then stamp those annotations so the
// FieldMapping YAML can emit DPF objects with a real serialNumber.
//
// Enumerator is the Intel-shaped seam. MockEnumerator is for kind/local
// e2e. PCIEnumerator scans sysfs for NVIDIA BlueField hardware.
package discovery

import (
	"fmt"
	"strconv"
	"strings"

	"k8s.io/apimachinery/pkg/runtime/schema"
)

// Annotation keys the FieldMapping YAML already consumes. Changing a
// value here without updating config/mappings/dataprocessingunit.yaml
// will starve the translator of hardware identity.
const (
	SerialNumberAnnotation = "provisioning.dpu.nvidia.com/serial-number"
	PCIAddressAnnotation   = "provisioning.dpu.nvidia.com/pci-address"
	BFBURLAnnotation       = "dpu.nvidia.com/bfb-url"
	FlavorAnnotation       = "dpu.nvidia.com/flavor"
	BFBNameAnnotation      = "dpu.nvidia.com/bfb"
	// ProductNameAnnotation is observed inventory, not the requested OPI model.
	ProductNameAnnotation = "discovery.opiproject.org/product-name"
)

// DPFPCIAddress converts a sysfs PCI address (0000:0f:00.0) to the DPF
// DPU.spec.pciAddress form (0000-0f-00).
func DPFPCIAddress(pci string) string {
	s := strings.ReplaceAll(strings.TrimSpace(pci), ":", "-")
	if i := strings.LastIndex(s, "."); i >= 0 {
		s = s[:i]
	}
	return s
}

// PCI vendor IDs this plugin can enumerate.
//
// Vendor alone is not a sufficient match for every vendor: see
// supportedVendors in pci.go, which pairs each vendor with the device IDs
// that are actually DPU functions.
// NVIDIAVendorID is Mellanox/NVIDIA, the BlueField vendor.
const NVIDIAVendorID uint16 = 0x15b3

// VendorAnnotations is the annotation key set one vendor's FieldMapping reads.
// The fields are the concepts; the values are that vendor's spelling of them.
type VendorAnnotations struct {
	// Serial is the board serial number. Every mapping requires it.
	Serial string
	// FirmwareURL is where the firmware bundle is fetched from (NVIDIA: BFB URL).
	FirmwareURL string
	// Flavor is the provisioning profile (NVIDIA: DPUFlavor).
	Flavor string
	// FirmwareName is the name of the firmware CR to reference (NVIDIA: BFB).
	FirmwareName string
}

var annotationsByVendor = map[uint16]VendorAnnotations{
	NVIDIAVendorID: {
		Serial:       SerialNumberAnnotation,
		FirmwareURL:  BFBURLAnnotation,
		Flavor:       FlavorAnnotation,
		FirmwareName: BFBNameAnnotation,
	},
}

// AnnotationsFor returns the annotation key set for a PCI vendor, and whether
// that vendor is one the annotator can stamp. It deliberately does not fall
// back to the NVIDIA keys: silently labelling an unknown card as NVIDIA is the
// bug this lookup exists to prevent.
func AnnotationsFor(vendorID uint16) (VendorAnnotations, bool) {
	keys, ok := annotationsByVendor[vendorID]
	return keys, ok
}

// Canonical --vendor spellings. Also the names AnnotationsFor's callers log.
const VendorNVIDIA = "nvidia"

// vendorNames maps the --vendor flag spelling to a PCI vendor ID.
var vendorNames = map[string]uint16{
	VendorNVIDIA: NVIDIAVendorID,
	"bluefield":  NVIDIAVendorID,
}

// ParseVendor resolves a vendor name ("nvidia") or hex PCI id ("0x15b3") to a
// vendor ID, so mock mode can rehearse supported vendors without hardware.
func ParseVendor(s string) (uint16, error) {
	key := strings.ToLower(strings.TrimSpace(s))
	if id, ok := vendorNames[key]; ok {
		return id, nil
	}
	if v, err := strconv.ParseUint(strings.TrimPrefix(key, "0x"), 16, 16); err == nil {
		if _, ok := annotationsByVendor[uint16(v)]; ok {
			return uint16(v), nil
		}
		return 0, fmt.Errorf("vendor %s is not a supported DPU vendor", s)
	}
	return 0, fmt.Errorf("unknown vendor %q: want nvidia or a hex PCI id", s)
}

// DataProcessingUnitGVK is the cluster-scoped OPI CR the annotator patches.
var DataProcessingUnitGVK = schema.GroupVersionKind{
	Group:   "config.openshift.io",
	Version: "v1",
	Kind:    "DataProcessingUnit",
}

// Device is one DPU function discovered on the node.
type Device struct {
	PCIAddress   string
	VendorID     uint16
	DeviceID     uint16
	SerialNumber string
	ProductName  string
}

// ValidateIdentity requires the two fields DPF provisioning consumes.
// Missing either one must block annotation (and therefore DPUDevice/DPU).
func ValidateIdentity(d Device) error {
	if strings.TrimSpace(d.PCIAddress) == "" {
		return fmt.Errorf("discovered device has empty PCI address")
	}
	if strings.TrimSpace(d.SerialNumber) == "" {
		return fmt.Errorf("discovered device %s has empty serial number", d.PCIAddress)
	}
	return nil
}

// Enumerator finds DPUs on this node. Intel's equivalent is
// platform.PciDevices() + ReadDeviceSerialNumber.
type Enumerator interface {
	Enumerate() ([]Device, error)
}
