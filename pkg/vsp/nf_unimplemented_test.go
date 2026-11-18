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

package vsp

import (
	"os"
	"path/filepath"
	"strings"
	"testing"

	pb "github.com/openshift/dpu-operator/dpu-api/gen"
	"google.golang.org/grpc/codes"
	"google.golang.org/grpc/status"
)

func validNF() *pb.NFRequest {
	return &pb.NFRequest{Input: "00:00:00:00:00:01", Output: "00:00:00:00:00:02"}
}

// B7: Create/DeleteNetworkFunction always return Unimplemented. Network
// functions are owned by ServiceFunctionChain → DPUService, not this RPC.
func TestNetworkFunctionRPCsReturnUnimplemented(t *testing.T) {
	ctx, conn, errc, cancel := startTestServer(t)
	cli := pb.NewNetworkFunctionServiceClient(conn)
	_, err := cli.CreateNetworkFunction(ctx, validNF())
	if status.Code(err) != codes.Unimplemented {
		t.Fatalf("create = %v, want Unimplemented", err)
	}
	if !strings.Contains(err.Error(), "ServiceFunctionChain") {
		t.Fatalf("create message = %v, want ServiceFunctionChain", err)
	}
	_, err = cli.DeleteNetworkFunction(ctx, validNF())
	if status.Code(err) != codes.Unimplemented {
		t.Fatalf("delete = %v, want Unimplemented", err)
	}
	waitStop(t, cancel, errc)
}

func TestVSPDocStatesNetworkFunctionUnimplemented(t *testing.T) {
	b, err := os.ReadFile(filepath.Join("..", "..", "docs", "vsp.md"))
	if err != nil {
		t.Fatal(err)
	}
	doc := string(b)
	for _, want := range []string{
		"Unimplemented",
		"CreateNetworkFunction",
		"DeleteNetworkFunction",
		"ServiceFunctionChain",
		"DPUService",
	} {
		if !strings.Contains(doc, want) {
			t.Errorf("docs/vsp.md missing B7 contract %q", want)
		}
	}
}

// VSP may list DPUServices read-only (SFC/translator owns create). It must
// not create/update/delete them.
func TestVSPRBACListsDPUServicesReadOnly(t *testing.T) {
	b := readRepoFile(t, "config", "vsp", "rbac.yaml")
	doc := strings.ReplaceAll(string(b), "\r\n", "\n")
	if !strings.Contains(doc, "svc.dpu.nvidia.com") || !strings.Contains(doc, "dpuservices") {
		t.Fatal("VSP RBAC must list DPUServices")
	}
	start := strings.Index(doc, "\n  - dpuservices\n")
	if start < 0 {
		t.Fatal("VSP RBAC must list dpuservices")
	}
	section := doc[start:]
	if end := strings.Index(section[1:], "\n- apiGroups:"); end >= 0 {
		section = section[:end+1]
	}
	for _, verb := range []string{"create", "update", "patch", "delete"} {
		if strings.Contains(section, "\n  - "+verb) {
			t.Fatalf("DPUService RBAC must not %s; VSP does not own Helm", verb)
		}
	}
	if !strings.Contains(doc, "dpuserviceinterfaces") || !strings.Contains(doc, "\n  - delete") {
		t.Fatal("VSP RBAC must create and delete DPUServiceInterface for host VFs")
	}
}
