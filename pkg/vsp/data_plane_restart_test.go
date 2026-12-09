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
	"net"
	"os"
	"testing"
	"time"

	opi "github.com/opiproject/opi-api/v1/gen/go/lifecycle/v1alpha1"
	"google.golang.org/grpc"
	"google.golang.org/grpc/credentials/insecure"
)

func freeTCPPort(t *testing.T) int32 {
	t.Helper()
	ln, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	defer func() { _ = ln.Close() }()
	return int32(ln.Addr().(*net.TCPAddr).Port)
}

func startDataPlaneServer(t *testing.T, port int32) (chan error, context.CancelFunc) {
	t.Helper()
	sock := fmt.Sprintf("%s/nvsp-dp-%d.sock", os.TempDir(), time.Now().UnixNano())
	t.Cleanup(func() { _ = os.Remove(sock) })
	srv := NewServer(nil, sock)
	srv.ServeDataPlane = true
	srv.ListenPort = port
	ctx, cancel := context.WithCancel(context.Background())
	t.Cleanup(cancel)
	errc := make(chan error, 1)
	go func() { errc <- srv.Start(ctx) }()
	unix := waitDial(t, sock)
	t.Cleanup(func() { _ = unix.Close() })
	return errc, cancel
}

func pingTCP(conn *grpc.ClientConn) error {
	ctx, cancel := context.WithTimeout(context.Background(), time.Second)
	defer cancel()
	_, err := opi.NewHeartbeatServiceClient(conn).Ping(ctx, &opi.PingRequest{SenderId: "test"})
	return err
}

// The host daemon calls Init once and keeps one connection to the address Init
// returned. After a VSP restart the listener must come back without a second
// Init, or Ping fails until the daemon is restarted.
func TestDataPlaneAnswersPingBeforeInitAndAfterRestart(t *testing.T) {
	port := freeTCPPort(t)
	addr := fmt.Sprintf("127.0.0.1:%d", port)

	errc, stop := startDataPlaneServer(t, port)

	conn, err := grpc.NewClient("passthrough:///"+addr, grpc.WithTransportCredentials(insecure.NewCredentials()))
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = conn.Close() })

	if err := pingTCP(conn); err != nil {
		t.Fatalf("ping before any Init: %v", err)
	}

	waitStop(t, stop, errc)
	// The data-plane listener closes just after Start returns.
	down := false
	for deadline := time.Now().Add(5 * time.Second); time.Now().Before(deadline); time.Sleep(50 * time.Millisecond) {
		if pingTCP(conn) != nil {
			down = true
			break
		}
	}
	if !down {
		t.Fatal("ping still succeeded after the VSP stopped")
	}

	errc2, stop2 := startDataPlaneServer(t, port)
	defer waitStop(t, stop2, errc2)

	deadline := time.Now().Add(15 * time.Second)
	var last error
	for time.Now().Before(deadline) {
		if last = pingTCP(conn); last == nil {
			return
		}
		time.Sleep(200 * time.Millisecond)
	}
	t.Fatalf("ping did not recover after the VSP restarted, without a second Init: %v", last)
}
