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
	"context"
	"errors"
	"os"
	"strings"
	"testing"
	"time"

	"k8s.io/client-go/rest"
	"sigs.k8s.io/controller-runtime/pkg/client/fake"
)

func TestSDKHelmClientAllowsPinnedDPFName(t *testing.T) {
	cl := fake.NewClientBuilder().WithScheme(lcmScheme()).Build()
	helm := NewSDKHelmClient(cl, &rest.Config{Host: "https://example.invalid"})
	cfg := mustNVIDIAConfig(t)
	if err := helm.guardMutation(cfg); err != nil {
		t.Fatalf("pinned dpf-operator install must be allowed: %v", err)
	}
}

func TestSDKHelmClientNeedsRESTConfig(t *testing.T) {
	cl := fake.NewClientBuilder().WithScheme(lcmScheme()).Build()
	helm := &SDKHelmClient{SecretHelmClient: NewSecretHelmClient(cl)}
	cfg := mustNVIDIAConfig(t)
	if _, err := helm.Install(context.Background(), cfg, nil); !errors.Is(err, ErrHelmMutationNotConfigured) {
		t.Fatalf("Install = %v, want ErrHelmMutationNotConfigured", err)
	}
}

func TestSDKHelmClientRefusesHelmArgs(t *testing.T) {
	cl := fake.NewClientBuilder().WithScheme(lcmScheme()).Build()
	helm := NewSDKHelmClient(cl, &rest.Config{Host: "https://example.invalid"})
	helm.ChartRoot = probeChartRoot(t)
	cfg := mustNVIDIAConfig(t)
	cfg.HelmArgs = []string{"--debug"}
	if err := helm.guardMutation(cfg); err == nil {
		t.Fatal("helm args must be rejected")
	}
}

func TestSDKHelmClientLoadsLocalChart(t *testing.T) {
	cl := fake.NewClientBuilder().WithScheme(lcmScheme()).Build()
	helm := NewSDKHelmClient(cl, &rest.Config{Host: "https://example.invalid"})
	helm.ChartRoot = probeChartRoot(t)
	cfg := ProbeHelmConfig("0.1.0")
	ch, err := helm.loadChart(cfg)
	if err != nil {
		t.Fatal(err)
	}
	if ch.Metadata.Name != HelmProbeChartName || ch.Metadata.Version != "0.1.0" {
		t.Fatalf("loaded %s@%s", ch.Metadata.Name, ch.Metadata.Version)
	}
}

func TestSDKHelmClientSourceImportsHelmSDK(t *testing.T) {
	// Compile-time presence of the SDK client is the gate that production
	// wiring can install dpf-operator. ClusterHelmClient remains probe-only.
	var _ HelmClient = (*SDKHelmClient)(nil)
}

// TestSDKHelmClientInstallUnderHelmInstallerLock guards the production
// deadlock: HelmInstaller.Ensure holds defaultReleaseLocks, then calls
// Install. Re-acquiring that mutex hung the live LCM reconcile forever.
func TestWritableHelmSettingsUsesTmp(t *testing.T) {
	t.Setenv("HELM_CACHE_HOME", t.TempDir())
	t.Setenv("HELM_CONFIG_HOME", t.TempDir())
	settings, err := writableHelmSettings()
	if err != nil {
		t.Fatal(err)
	}
	if settings.RepositoryCache == "" || settings.RepositoryConfig == "" {
		t.Fatalf("empty helm paths: %+v", settings)
	}
	if settings.RegistryConfig == "" {
		t.Fatal("empty helm registry config path")
	}
	if _, err := os.Stat(settings.RepositoryCache); err != nil {
		t.Fatalf("repository cache missing: %v", err)
	}
}

func TestSDKHelmClientLoadChartOCISetsRegistryClient(t *testing.T) {
	t.Setenv("HELM_CACHE_HOME", t.TempDir())
	t.Setenv("HELM_CONFIG_HOME", t.TempDir())
	helm := NewSDKHelmClient(nil, nil)
	cfg := DefaultKamajiInstallConfig()
	if !strings.HasPrefix(cfg.ChartRepo, "oci://") {
		t.Fatalf("kamaji pin must stay OCI, got %q", cfg.ChartRepo)
	}
	ch, err := helm.loadChart(cfg)
	if err != nil {
		// Offline / blocked registry is OK; Helm's nil-client path is not.
		if strings.Contains(err.Error(), "missing registry client") {
			t.Fatalf("OCI load must construct a registry client, got %v", err)
		}
		t.Logf("OCI load failed without registry-client bug (acceptable offline): %v", err)
		return
	}
	if ch.Metadata.Name != cfg.ChartName {
		t.Fatalf("chart name %q, want %q", ch.Metadata.Name, cfg.ChartName)
	}
}

func TestNewHelmRegistryClient(t *testing.T) {
	t.Setenv("HELM_CACHE_HOME", t.TempDir())
	t.Setenv("HELM_CONFIG_HOME", t.TempDir())
	settings, err := writableHelmSettings()
	if err != nil {
		t.Fatal(err)
	}
	client, err := newHelmRegistryClient(settings)
	if err != nil {
		t.Fatal(err)
	}
	if client == nil {
		t.Fatal("nil registry client")
	}
}

func TestDownloadOCIChartRequiresRegistryClientPath(t *testing.T) {
	t.Setenv("HELM_CACHE_HOME", t.TempDir())
	t.Setenv("HELM_CONFIG_HOME", t.TempDir())
	settings, err := writableHelmSettings()
	if err != nil {
		t.Fatal(err)
	}
	saved, err := downloadOCIChart("oci://ghcr.io/nvidia/charts/kamaji", "1.4.0", settings)
	if err != nil {
		if strings.Contains(err.Error(), "missing registry client") {
			t.Fatalf("downloadOCIChart must not omit RegistryClient, got %v", err)
		}
		t.Logf("OCI download failed without registry-client bug (acceptable offline): %v", err)
		return
	}
	if strings.TrimSpace(saved) == "" {
		t.Fatal("empty chart path from successful OCI download")
	}
}

func TestSDKHelmClientInstallUnderHelmInstallerLock(t *testing.T) {
	cfg := mustNVIDIAConfig(t)
	unlock := defaultReleaseLocks.acquire(releaseKey(cfg.Namespace, cfg.ReleaseName))
	defer unlock()

	done := make(chan struct{})
	go func() {
		defer close(done)
		helm := NewSDKHelmClient(nil, nil)
		_, _ = helm.Install(context.Background(), cfg, nil)
	}()
	select {
	case <-done:
	case <-time.After(2 * time.Second):
		t.Fatal("SDKHelmClient.Install deadlocked while defaultReleaseLocks was held")
	}
}
