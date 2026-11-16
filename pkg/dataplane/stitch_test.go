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

import "testing"

func TestStitchDefaultChainOnePortPerVF(t *testing.T) {
	switches, ok := Stitch([]PortLabel{
		{"vf": "pf0vf1"},
		{"vf": "pf0vf2"},
	}, nil, PortLabel{"uplink": "p0"})
	if !ok || len(switches) != 1 {
		t.Fatalf("ok=%v switches=%v", ok, switches)
	}
	ports := switches[0].(map[string]any)["ports"].([]any)
	if len(ports) != 3 {
		t.Fatalf("ports=%d, want one per VF plus uplink", len(ports))
	}
}

func TestStitchOverlappingFunctions(t *testing.T) {
	switches, ok := Stitch([]PortLabel{{"vf": "pf0vf1"}}, []string{"fw", "nat"}, PortLabel{"uplink": "p0"})
	if !ok || len(switches) != 3 {
		t.Fatalf("ok=%v n=%d", ok, len(switches))
	}
}

func TestStitchRefusesSinglePort(t *testing.T) {
	if _, ok := Stitch(nil, []string{"fw"}, nil); ok {
		t.Fatal("a function with no VF and no uplink cannot form a two-port switch")
	}
}
