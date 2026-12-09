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
	"fmt"
	"regexp"
	"strconv"
	"strings"

	evpn "github.com/opiproject/opi-api/network/evpn-gw/v1alpha1/gen/go"
	"google.golang.org/grpc/codes"
	"google.golang.org/grpc/status"
	"google.golang.org/protobuf/types/known/emptypb"
	"k8s.io/apimachinery/pkg/apis/meta/v1/unstructured"
	"k8s.io/apimachinery/pkg/runtime/schema"
)

// DPUServiceGVK is the DPF workload object the SFC translator applies.
// Kept for scheme registration; NetworkFunction RPCs do not mutate it (B7).
var DPUServiceGVK = schema.GroupVersionKind{
	Group: "svc.dpu.nvidia.com", Version: "v1alpha1", Kind: "DPUService",
}

// DPUServiceInterfaceGVK is the host object DPF projects to a tenant ServiceInterface.
var DPUServiceInterfaceGVK = schema.GroupVersionKind{
	Group: "svc.dpu.nvidia.com", Version: "v1alpha1", Kind: "DPUServiceInterface",
}

// DPUServiceChainGVK is the host object DPF projects to a tenant ServiceChain.
var DPUServiceChainGVK = schema.GroupVersionKind{
	Group: "svc.dpu.nvidia.com", Version: "v1alpha1", Kind: "DPUServiceChain",
}

var hostVFName = regexp.MustCompile(`(?:^|/)host(\d+)-(\d+)$`)

// VFBridge applies and deletes the DPF interface for one host VF.
type VFBridge interface {
	Apply(ctx context.Context, dpuName, namespace string, vf int) error
	Delete(ctx context.Context, dpuName, namespace string, vf int) error
}

// DPULocator names the DPF DPU this VSP is serving.
type DPULocator interface {
	Locate(ctx context.Context) (name, namespace string, err error)
}

type bridgeServer struct {
	evpn.UnimplementedBridgePortServiceServer
	s *Server
}

func parseHostVF(name string) (pf, vf int, err error) {
	m := hostVFName.FindStringSubmatch(name)
	if m == nil {
		return 0, 0, fmt.Errorf("bridge port %q is not host<pf>-<vf>", name)
	}
	pf, err = strconv.Atoi(m[1])
	if err != nil {
		return 0, 0, err
	}
	vf, err = strconv.Atoi(m[2])
	if err != nil {
		return 0, 0, err
	}
	return pf, vf, nil
}

func (b *bridgeServer) CreateBridgePort(
	ctx context.Context,
	in *evpn.CreateBridgePortRequest,
) (*evpn.BridgePort, error) {
	name := ""
	if in.GetBridgePort() != nil {
		name = in.GetBridgePort().GetName()
	}
	if name == "" {
		name = in.GetBridgePortId()
	}
	pf, vf, err := parseHostVF(name)
	if err != nil {
		return nil, status.Error(codes.InvalidArgument, err.Error())
	}
	if pf != 0 || vf == 0 {
		return nil, status.Errorf(codes.InvalidArgument, "only PF0 VF1 onward is in the pool, got host%d-%d", pf, vf)
	}
	if b.s.PoolFunc != nil {
		pool, err := b.s.PoolFunc()
		if err != nil {
			return nil, status.Errorf(codes.FailedPrecondition, "vf pool: %v", err)
		}
		if _, ok := pool.Contains(vf); !ok {
			return nil, status.Errorf(codes.InvalidArgument, "VF %d is not in the pool", vf)
		}
	}
	if b.s.Bridges == nil || b.s.DPU == nil {
		return nil, status.Error(codes.FailedPrecondition, "bridge port writer is not configured")
	}
	dpuName, ns, err := b.s.DPU.Locate(ctx)
	if err != nil {
		return nil, status.Errorf(codes.FailedPrecondition, "locate DPU: %v", err)
	}
	if err := b.s.Bridges.Apply(ctx, dpuName, ns, vf); err != nil {
		return nil, status.Errorf(codes.Unavailable, "apply DPUServiceInterface: %v", err)
	}
	return &evpn.BridgePort{Name: name, Spec: in.GetBridgePort().GetSpec()}, nil
}

func (b *bridgeServer) DeleteBridgePort(
	ctx context.Context,
	in *evpn.DeleteBridgePortRequest,
) (*emptypb.Empty, error) {
	pf, vf, err := parseHostVF(in.GetName())
	if err != nil {
		if in.GetAllowMissing() {
			return &emptypb.Empty{}, nil
		}
		return nil, status.Error(codes.InvalidArgument, err.Error())
	}
	if b.s.Bridges == nil || b.s.DPU == nil {
		return nil, status.Error(codes.FailedPrecondition, "bridge port writer is not configured")
	}
	dpuName, ns, err := b.s.DPU.Locate(ctx)
	if err != nil {
		return nil, status.Errorf(codes.FailedPrecondition, "locate DPU: %v", err)
	}
	if err := b.s.Bridges.Delete(ctx, dpuName, ns, vf); err != nil {
		return nil, err
	}
	_ = pf
	return &emptypb.Empty{}, nil
}

// HostVFInterface is the DPUServiceInterface for one host VF.
// parentInterfaceRef is p0-<dpu>, which is the name DPF gives the uplink.
func HostVFInterface(namespace, dpu string, vf int) *unstructured.Unstructured {
	obj := &unstructured.Unstructured{Object: map[string]any{}}
	obj.SetGroupVersionKind(DPUServiceInterfaceGVK)
	obj.SetNamespace(namespace)
	obj.SetName(fmt.Sprintf("opi-%s-pf0vf%d", sanitizeName(dpu), vf))
	obj.SetLabels(map[string]string{
		"vf":                     fmt.Sprintf("pf0vf%d", vf),
		"opi.nvidia.com/host-vf": "true",
		"opi.nvidia.com/dpu":     sanitizeName(dpu),
	})
	obj.SetAnnotations(map[string]string{"opi.nvidia.com/dpu-name": dpu})
	spec := map[string]any{
		"interfaceType": "vf",
		"node":          dpu,
		"vf": map[string]any{
			"parentInterfaceRef": "p0-" + dpu,
			"pfID":               int64(0),
			"vfID":               int64(vf),
		},
	}
	_ = unstructured.SetNestedMap(obj.Object, map[string]any{
		"spec": map[string]any{
			"template": map[string]any{
				"metadata": map[string]any{"labels": map[string]any{
					"vf":                     fmt.Sprintf("pf0vf%d", vf),
					"opi.nvidia.com/host-vf": "true",
					"opi.nvidia.com/dpu":     sanitizeName(dpu),
				}},
				"spec": spec,
			},
		},
	}, "spec", "template")
	return obj
}

func sanitizeName(s string) string {
	s = strings.ToLower(s)
	var b strings.Builder
	for _, r := range s {
		if (r >= 'a' && r <= 'z') || (r >= '0' && r <= '9') || r == '-' {
			b.WriteRune(r)
		} else {
			b.WriteByte('-')
		}
	}
	return strings.Trim(b.String(), "-")
}
