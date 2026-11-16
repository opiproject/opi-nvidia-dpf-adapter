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
	"os"
	"path/filepath"
	"runtime"
	"testing"
)

func TestLoadPoolSkipsVF0AndDoesNotWriteNumVFs(t *testing.T) {
	if runtime.GOOS == "windows" {
		t.Skip("PCI sysfs names contain ':'")
	}
	root := t.TempDir()
	pf := "0000:0d:00.0"
	dev := filepath.Join(root, "bus", "pci", "devices", pf)
	if err := os.MkdirAll(dev, 0o755); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(dev, "vendor"), []byte("0x15b3\n"), 0o644); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(dev, "sriov_numvfs"), []byte("4\n"), 0o644); err != nil {
		t.Fatal(err)
	}
	for i := 0; i < 4; i++ {
		target := filepath.Join(root, "bus", "pci", "devices", "0000:0d:00."+string(rune('1'+i)))
		// virtfnN -> sibling directory. Use a relative link the way sysfs does.
		name := "0000:0d:01." + string(rune('0'+i))
		if err := os.Symlink("../"+name, filepath.Join(dev, "virtfn"+string(rune('0'+i)))); err != nil {
			t.Skip("symlink is required to fake sysfs virtfn links: " + err.Error())
		}
		_ = target
	}

	before, err := os.ReadFile(filepath.Join(dev, "sriov_numvfs"))
	if err != nil {
		t.Fatal(err)
	}
	pool, err := LoadPool(root, "")
	if err != nil {
		t.Fatal(err)
	}
	after, err := os.ReadFile(filepath.Join(dev, "sriov_numvfs"))
	if err != nil {
		t.Fatal(err)
	}
	if string(before) != string(after) {
		t.Fatalf("sriov_numvfs changed %q -> %q", before, after)
	}
	if pool.NumVFs != 4 || pool.PFPCI != pf {
		t.Fatalf("pool=%+v", pool)
	}
	if _, ok := pool.Contains(0); ok {
		t.Fatal("VF0 must not be in the pool")
	}
	if pci, ok := pool.Contains(1); !ok || pci != "0000:0d:01.1" {
		t.Fatalf("VF1=%q ok=%v", pci, ok)
	}
	if pool.Size() != 3 {
		t.Fatalf("size=%d, want VF1..VF3", pool.Size())
	}
	ids := pool.DeviceIDs()
	if ids["0000:0d:01.1"] != "0000:0d:01.1" {
		t.Fatalf("ids=%v", ids)
	}
}

func TestSetNumVfsRejectsCountAbovePool(t *testing.T) {
	pool := VFPool{NumVFs: 46, VFs: []VF{{Index: 1, PCI: "0000:0d:01.0"}, {Index: 2, PCI: "0000:0d:01.1"}}}
	if _, err := pool.checkCount(46); err == nil {
		t.Fatal("requested count above the usable pool must fail")
	}
	got, err := pool.checkCount(2)
	if err != nil || got != 2 {
		t.Fatalf("got %d err %v", got, err)
	}
}
