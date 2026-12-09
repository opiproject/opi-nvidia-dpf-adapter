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
	"fmt"
	"os"
	"path/filepath"
	"slices"
	"strconv"
	"strings"
)

// VF is one host virtual function the OPI pool may hand to a pod.
// Index 0 is never included: on BlueField-3 it is the DPF management channel.
type VF struct {
	Index int
	PCI   string
}

// VFPool is the host VFs on one PF that OPI may use.
// NumVFs is the sysfs sriov_numvfs value. Usable is VF 1 through NumVFs-1.
type VFPool struct {
	PFPCI  string
	NumVFs int
	VFs    []VF
}

// Contains reports the PCI address of vf when it is in the pool.
func (p VFPool) Contains(vf int) (string, bool) {
	for _, v := range p.VFs {
		if v.Index == vf {
			return v.PCI, true
		}
	}
	return "", false
}

// Size is the number of VFs OPI may allocate.
func (p VFPool) Size() int { return len(p.VFs) }

// checkCount accepts a daemon SetNumVfs request when the pool already has
// at least that many usable VFs. The returned count is the pool size.
// It does not write sriov_numvfs.
func (p VFPool) checkCount(requested int) (int, error) {
	if requested > p.Size() {
		return 0, fmt.Errorf(
			"requested %d VFs but the pool has %d usable VFs (VF0 is reserved; sriov_numvfs is not written)",
			requested,
			p.Size(),
		)
	}
	return p.Size(), nil
}

// DeviceIDs maps each usable VF PCI address to itself.
// The daemon device plugin uses the map key and Device.ID as the allocatable ID.
func (p VFPool) DeviceIDs() map[string]string {
	out := make(map[string]string, len(p.VFs))
	for _, v := range p.VFs {
		out[v.PCI] = v.PCI
	}
	return out
}

// LoadPool reads a sysfs tree. pfPCI empty selects the lowest-address
// physical function that already has VFs. It never writes sriov_numvfs.
func LoadPool(root, pfPCI string) (VFPool, error) {
	if root == "" {
		root = "/sys"
	}
	if pfPCI == "" {
		found, err := lowestPFWithVFs(root)
		if err != nil {
			return VFPool{}, err
		}
		pfPCI = found
	}
	return readPFPool(root, pfPCI)
}

func lowestPFWithVFs(root string) (string, error) {
	dir := filepath.Join(root, "bus", "pci", "devices")
	entries, err := os.ReadDir(dir)
	if err != nil {
		return "", fmt.Errorf("scan pci devices: %w", err)
	}
	var candidates []string
	for _, e := range entries {
		name := e.Name()
		dev := filepath.Join(dir, name)
		if _, err := os.Lstat(filepath.Join(dev, "physfn")); err == nil {
			continue
		}
		vendor, err := os.ReadFile(filepath.Join(dev, "vendor"))
		if err != nil || strings.TrimSpace(string(vendor)) != "0x15b3" {
			continue
		}
		n, err := readNumVFs(dev)
		if err != nil || n < 2 {
			continue
		}
		candidates = append(candidates, name)
	}
	if len(candidates) == 0 {
		return "", fmt.Errorf("no NVIDIA PF with sriov_numvfs >= 2 under %s", dir)
	}
	slices.Sort(candidates)
	return candidates[0], nil
}

func readPFPool(root, pfPCI string) (VFPool, error) {
	dev := filepath.Join(root, "bus", "pci", "devices", pfPCI)
	n, err := readNumVFs(dev)
	if err != nil {
		return VFPool{}, err
	}
	pool := VFPool{PFPCI: pfPCI, NumVFs: n}
	// VF0 is the management channel. The last index DPF created is N-1,
	// and index N-1 is kept out of the pool so OPI never consumes a VF
	// DPF may still be using at the top of the range. Usable is 1..N-2
	// when N > 2. Spike S1: N=46, pool is VF1 onward, never VF0.
	// "VF1 onward" includes VF45 (N-1). Do not drop the top VF.
	for i := 1; i < n; i++ {
		link, err := os.Readlink(filepath.Join(dev, fmt.Sprintf("virtfn%d", i)))
		if err != nil {
			return VFPool{}, fmt.Errorf("read %s virtfn%d: %w", pfPCI, i, err)
		}
		pci := filepath.Base(link)
		pool.VFs = append(pool.VFs, VF{Index: i, PCI: pci})
	}
	return pool, nil
}

func readNumVFs(dev string) (int, error) {
	b, err := os.ReadFile(filepath.Join(dev, "sriov_numvfs"))
	if err != nil {
		return 0, fmt.Errorf("read sriov_numvfs: %w", err)
	}
	n, err := strconv.Atoi(strings.TrimSpace(string(b)))
	if err != nil {
		return 0, fmt.Errorf("parse sriov_numvfs %q: %w", string(b), err)
	}
	return n, nil
}
