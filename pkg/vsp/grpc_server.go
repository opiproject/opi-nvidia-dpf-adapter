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

// Package vsp is the NVIDIA Vendor-Specific Plugin gRPC surface.
//
// The in-tree dpu-operator daemon dials a unix socket and expects
// LifeCycle.Init plus DeviceService.GetDevices. One listener multiplexes:
//
//   - opi-api lifecycle (opi_api.lifecycle.v1alpha1.*) — what GrpcPlugin
//     currently dials for Init/GetDevices
//   - dpu-api Vendor.* — NetworkFunction Create/Delete return Unimplemented
//     (B7; SFC→DPUService owns NFs) plus the vendor handshake RPCs
//
// Generated stubs are imported; this repo does not run protoc.
package vsp

import (
	"context"
	"fmt"
	"net"
	"os"
	"path/filepath"
	"sync"
	"time"

	"github.com/go-logr/logr"
	pb "github.com/openshift/dpu-operator/dpu-api/gen"
	evpn "github.com/opiproject/opi-api/network/evpn-gw/v1alpha1/gen/go"
	opi "github.com/opiproject/opi-api/v1/gen/go/lifecycle/v1alpha1"
	"google.golang.org/grpc"
	"google.golang.org/grpc/codes"
	"google.golang.org/grpc/reflection"
	"google.golang.org/grpc/status"
	ctrl "sigs.k8s.io/controller-runtime"

	"github.com/sknrao/opi-nvidia-dpf-adapter/pkg/discovery"
)

// DefaultSocket is where dpu-operator's GrpcPlugin dials the VSP.
const DefaultSocket = "/var/run/dpu-daemon/vendor-plugin/vendor-plugin.sock"

// SocketDirPerm is the official PathManager contract: the socket
// directory is root-only, not world-writable.
const SocketDirPerm = 0o700

const (
	defaultIP   = "127.0.0.1"
	defaultPort = int32(50051)
	healthOK    = "Healthy"
)

// Server implements the vendor plugin RPCs the upstream daemon dials.
type Server struct {
	pb.UnimplementedLifeCycleServiceServer
	pb.UnimplementedDeviceServiceServer
	pb.UnimplementedNetworkFunctionServiceServer
	pb.UnimplementedHeartbeatServiceServer

	Enumerator discovery.Enumerator
	SocketPath string
	Log        logr.Logger

	// ServeDataPlane is set on a hardware node. Init then waits for the
	// DPF DPU, listens on localhost for BridgePort and Ping, and
	// GetDevices/SetNumVfs use the VF pool.
	ServeDataPlane bool
	// Gate reports whether the DPF DPU for this card is Ready.
	// Nil means ready. The host daemon treats a Ping error as unhealthy,
	// so a false gate returns Unavailable.
	Gate func(ctx context.Context) (bool, error)
	// PoolFunc reads the host VF pool. It must not write sriov_numvfs.
	PoolFunc func() (VFPool, error)
	Bridges  VFBridge
	DPU      DPULocator
	// ListenPort is the localhost port for the data-plane server.
	// Zero chooses an ephemeral port.
	ListenPort int32

	grpcServer *grpc.Server
	life       context.Context
	tcpMu      sync.Mutex
	tcpLn      net.Listener
	boundPort  int32
}

// NewServer returns a VSP gRPC server. SocketPath defaults to DefaultSocket.
func NewServer(enum discovery.Enumerator, socket string) *Server {
	if socket == "" {
		socket = DefaultSocket
	}
	return &Server{
		Enumerator: enum,
		SocketPath: socket,
		Log:        ctrl.Log.WithName("nvidia-vsp"),
	}
}

// Init answers the daemon's health handshake.
// On the data-plane path it returns Unavailable until the DPF DPU is Ready,
// then returns the localhost address the daemon dials for BridgePort and Ping.
func (s *Server) Init(ctx context.Context, req *pb.InitRequest) (*pb.IpPort, error) {
	s.Log.Info("Init", "dpuMode", req.GetDpuMode(), "dpuIdentifier", req.GetDpuIdentifier())
	if err := s.notReady(ctx); err != nil {
		return nil, err
	}
	if !s.ServeDataPlane {
		return &pb.IpPort{Ip: defaultIP, Port: defaultPort}, nil
	}
	ip, port, err := s.ensureTCP()
	if err != nil {
		return nil, err
	}
	return &pb.IpPort{Ip: ip, Port: port}, nil
}

func (s *Server) notReady(ctx context.Context) error {
	if s.Gate == nil {
		return nil
	}
	ok, err := s.Gate(ctx)
	if err != nil {
		return err
	}
	if !ok {
		return status.Error(codes.Unavailable, "DPF DPU is not Ready")
	}
	return nil
}

// GetDevices reports BlueField functions found by the enumerator.
// On the data-plane path the IDs are the pool VF PCI addresses.
func (s *Server) GetDevices(_ context.Context, _ *pb.Empty) (*pb.DeviceListResponse, error) {
	if s.PoolFunc != nil {
		pool, err := s.PoolFunc()
		if err != nil {
			return nil, fmt.Errorf("vf pool: %w", err)
		}
		devices := make(map[string]*pb.Device, pool.Size())
		for pci := range pool.DeviceIDs() {
			devices[pci] = &pb.Device{ID: pci, Health: healthOK}
		}
		s.Log.Info("GetDevices", "pool", pool.Size())
		return &pb.DeviceListResponse{Devices: devices}, nil
	}
	if s.Enumerator == nil {
		return nil, fmt.Errorf("no hardware enumerator configured")
	}
	found, err := discovery.LiveDevices(s.Enumerator)
	if err != nil {
		return nil, fmt.Errorf("enumerate nvidia dpu: %w", err)
	}
	devices := make(map[string]*pb.Device, len(found))
	for _, d := range found {
		id := d.PCIAddress
		devices[id] = &pb.Device{
			ID:     d.SerialNumber,
			Health: healthOK,
		}
	}
	s.Log.Info("GetDevices", "count", len(devices))
	return &pb.DeviceListResponse{Devices: devices}, nil
}

// SetNumVfs checks the pool DPF already created. It never writes sriov_numvfs.
// The returned count is the usable pool size.
func (s *Server) SetNumVfs(_ context.Context, req *pb.VfCount) (*pb.VfCount, error) {
	s.Log.Info("SetNumVfs", "vfCnt", req.GetVfCnt())
	if s.PoolFunc == nil {
		return &pb.VfCount{VfCnt: req.GetVfCnt()}, nil
	}
	pool, err := s.PoolFunc()
	if err != nil {
		return nil, fmt.Errorf("vf pool: %w", err)
	}
	n, err := pool.checkCount(int(req.GetVfCnt()))
	if err != nil {
		return nil, status.Error(codes.FailedPrecondition, err.Error())
	}
	return &pb.VfCount{VfCnt: int32(n)}, nil
}

// CreateNetworkFunction always returns Unimplemented (B7). Only a daemon
// on the DPU calls this RPC; BlueField does not run one. Network functions
// are realized by ServiceFunctionChain → DPUService, not this RPC.
func (s *Server) CreateNetworkFunction(_ context.Context, req *pb.NFRequest) (*pb.Empty, error) {
	s.Log.Info("CreateNetworkFunction unimplemented", "input", req.GetInput(), "output", req.GetOutput())
	return nil, status.Error(codes.Unimplemented, "network functions are realized by ServiceFunctionChain, not this RPC")
}

// DeleteNetworkFunction always returns Unimplemented (B7). Same ownership
// as CreateNetworkFunction: SFC/translator/DPF, not the VSP.
func (s *Server) DeleteNetworkFunction(_ context.Context, req *pb.NFRequest) (*pb.Empty, error) {
	s.Log.Info("DeleteNetworkFunction unimplemented", "input", req.GetInput(), "output", req.GetOutput())
	return nil, status.Error(codes.Unimplemented, "network functions are realized by ServiceFunctionChain, not this RPC")
}

// Ping reports the VSP process as healthy when the DPF DPU is Ready.
// A not-ready card returns Unavailable. The host daemon treats any RPC
// error as an unhealthy ping and leaves Ready false.
func (s *Server) Ping(ctx context.Context, _ *pb.PingRequest) (*pb.PingResponse, error) {
	if err := s.notReady(ctx); err != nil {
		return nil, err
	}
	return &pb.PingResponse{
		Timestamp:   time.Now().Unix(),
		ResponderId: "opi-nvidia-vsp",
		Healthy:     true,
	}, nil
}

// Start serves gRPC on the unix socket until ctx is cancelled.
// It implements manager.Runnable so cmd/vsp can mgr.Add it.
func (s *Server) Start(ctx context.Context) error {
	s.life = ctx
	if err := os.MkdirAll(filepath.Dir(s.SocketPath), SocketDirPerm); err != nil {
		return fmt.Errorf("create vendor plugin socket dir: %w", err)
	}
	if err := os.Remove(s.SocketPath); err != nil && !os.IsNotExist(err) {
		return fmt.Errorf("remove stale vendor plugin socket: %w", err)
	}
	ln, err := net.Listen("unix", s.SocketPath)
	if err != nil {
		return fmt.Errorf("listen %s: %w", s.SocketPath, err)
	}

	s.grpcServer = grpc.NewServer()
	pb.RegisterLifeCycleServiceServer(s.grpcServer, s)
	pb.RegisterDeviceServiceServer(s.grpcServer, s)
	pb.RegisterNetworkFunctionServiceServer(s.grpcServer, s)
	pb.RegisterHeartbeatServiceServer(s.grpcServer, s)
	evpn.RegisterBridgePortServiceServer(s.grpcServer, &bridgeServer{s: s})
	hs := &opiHandshake{s: s}
	opi.RegisterLifeCycleServiceServer(s.grpcServer, hs)
	opi.RegisterDeviceServiceServer(s.grpcServer, hs)
	opi.RegisterHeartbeatServiceServer(s.grpcServer, hs)
	reflection.Register(s.grpcServer)

	s.Log.Info("serving vendor plugin", "socket", s.SocketPath)

	if s.ServeDataPlane {
		// Open the data-plane listener with the process, not on the first Init.
		// The host daemon calls Init once and keeps its connection to the address
		// Init returned. After a VSP restart that connection redials the same
		// address, so the listener has to be back without a second Init. Ping
		// stays Unavailable until the DPF DPU is Ready. If the listen fails here,
		// Init tries again.
		if _, _, err := s.ensureTCP(); err != nil {
			s.Log.Error(err, "data-plane listener did not start; Init will retry")
		}
	}

	go func() {
		<-ctx.Done()
		s.grpcServer.GracefulStop()
		_ = ln.Close()
	}()

	if err := s.grpcServer.Serve(ln); err != nil && ctx.Err() == nil {
		return err
	}
	return nil
}

// NeedLeaderElection reports that the unix socket must run on every node,
// not only the elected leader.
func (s *Server) NeedLeaderElection() bool {
	return false
}

// ensureTCP serves BridgePort and the OPI heartbeat on localhost.
// The host daemon dials the address Init returns; that dial is TCP.
func (s *Server) ensureTCP() (string, int32, error) {
	s.tcpMu.Lock()
	defer s.tcpMu.Unlock()
	if s.tcpLn != nil {
		return defaultIP, s.boundPort, nil
	}
	ln, err := net.Listen("tcp", fmt.Sprintf("%s:%d", defaultIP, s.ListenPort))
	if err != nil {
		return "", 0, fmt.Errorf("listen data plane: %w", err)
	}
	gs := grpc.NewServer()
	evpn.RegisterBridgePortServiceServer(gs, &bridgeServer{s: s})
	opi.RegisterHeartbeatServiceServer(gs, &opiHandshake{s: s})
	s.tcpLn = ln
	s.boundPort = int32(ln.Addr().(*net.TCPAddr).Port)
	go func() { _ = gs.Serve(ln) }()
	go func() {
		if s.life == nil {
			return
		}
		<-s.life.Done()
		gs.Stop()
		_ = ln.Close()
	}()
	s.Log.Info("serving data plane", "addr", defaultIP, "port", s.boundPort)
	return defaultIP, s.boundPort, nil
}
