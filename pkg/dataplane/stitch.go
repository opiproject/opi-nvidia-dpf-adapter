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

// Package dataplane builds DPF service-chain switches from OPI intent.
// One switch port matches exactly one service interface. DPF rejects a
// port whose labels match more than one interface.
package dataplane

// PortLabel is the matchLabels map for one chain port.
type PortLabel map[string]string

// Stitch builds the switch list for one node.
//
// With no network functions the chain is one switch: each host VF, then
// the uplink. With functions n1..nk the switches are
// [host VFs, n1-in], [n1-out, n2-in], ..., [nk-out, uplink].
//
// ok is false when any switch would have fewer than two ports. The caller
// keeps the previous chain in that case.
func Stitch(vfs []PortLabel, functions []string, uplink PortLabel) (switches []any, ok bool) {
	var ports []any
	for _, vf := range vfs {
		ports = append(ports, port(vf))
	}
	if len(functions) == 0 {
		if len(uplink) > 0 {
			ports = append(ports, port(uplink))
		}
		if len(ports) == 0 {
			return nil, false
		}
		return []any{map[string]any{"ports": ports}}, true
	}
	first := append(ports, port(endLabel(functions[0], "in")))
	if len(first) < 2 {
		return nil, false
	}
	switches = append(switches, map[string]any{"ports": first})
	for i := 0; i < len(functions)-1; i++ {
		switches = append(switches, map[string]any{"ports": []any{
			port(endLabel(functions[i], "out")),
			port(endLabel(functions[i+1], "in")),
		}})
	}
	last := []any{port(endLabel(functions[len(functions)-1], "out"))}
	if len(uplink) > 0 {
		last = append(last, port(uplink))
	}
	if len(last) < 2 {
		return nil, false
	}
	switches = append(switches, map[string]any{"ports": last})
	return switches, true
}

func endLabel(function, end string) PortLabel {
	return PortLabel{"service": function, "opi.nvidia.com/end": end}
}

func port(labels PortLabel) any {
	copied := map[string]any{}
	for k, v := range labels {
		copied[k] = v
	}
	return map[string]any{"serviceInterface": map[string]any{"matchLabels": copied}}
}
