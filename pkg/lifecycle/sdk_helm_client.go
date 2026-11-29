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
	"fmt"
	"os"
	"path/filepath"
	"strings"
	"time"

	"helm.sh/helm/v3/pkg/action"
	"helm.sh/helm/v3/pkg/chart"
	"helm.sh/helm/v3/pkg/chart/loader"
	"helm.sh/helm/v3/pkg/cli"
	"helm.sh/helm/v3/pkg/downloader"
	"helm.sh/helm/v3/pkg/getter"
	"helm.sh/helm/v3/pkg/registry"
	"helm.sh/helm/v3/pkg/release"
	"k8s.io/apimachinery/pkg/api/meta"
	"k8s.io/client-go/discovery"
	"k8s.io/client-go/discovery/cached/memory"
	"k8s.io/client-go/rest"
	"k8s.io/client-go/restmapper"
	"k8s.io/client-go/tools/clientcmd"
	clientcmdapi "k8s.io/client-go/tools/clientcmd/api"
	"sigs.k8s.io/controller-runtime/pkg/client"
)

// SDKHelmClient installs, upgrades, rolls back, and uninstalls the pinned
// NVIDIA dpf-operator chart through the Helm Go SDK. It observes existing
// releases via SecretHelmClient (no second storage format).
//
// Ownership: every install stamps ReleaseOwnerLabel / ReleaseModeLabel on
// the Helm release. Upgrade / Rollback / Uninstall require ManagedByAdapter.
// Install/Upgrade also set TakeOwnership so lab-seeded DPF CRDs (applied
// before the chart) are adopted instead of failing with
// "invalid ownership metadata".
type SDKHelmClient struct {
	*SecretHelmClient
	RESTConfig *rest.Config
	// ChartRoot, when set, loads a local chart directory
	// (<ChartRoot>/<version>) instead of pulling ChartRepo. Used by tests.
	ChartRoot string
	// Timeout bounds install/upgrade waits. Zero uses the Helm default.
	Timeout time.Duration
	Locks   *ReleaseLocks
}

// NewSDKHelmClient is the production Helm wiring for EnsureInstalled.
func NewSDKHelmClient(c client.Client, cfg *rest.Config) *SDKHelmClient {
	return &SDKHelmClient{
		SecretHelmClient: NewSecretHelmClient(c),
		RESTConfig:       cfg,
	}
}

// SDKHelmClient must NOT acquire defaultReleaseLocks. Callers already hold
// that mutex: HelmInstaller.Ensure and CleanupInstallations. Re-locking the
// same key deadlocks (sync.Mutex is not reentrant). Same rule as
// SecretHelmClient.ClaimRelease → claimReleaseLocks.
// Optional s.Locks is reserved for tests that call Install/Upgrade directly
// without HelmInstaller; production NewSDKHelmClient leaves it nil.

func (s *SDKHelmClient) Install(ctx context.Context, cfg InstallConfig, values map[string]any) (HelmRelease, error) {
	if err := s.guardMutation(cfg); err != nil {
		return HelmRelease{}, err
	}
	unlock := s.directCallUnlock(cfg)
	defer unlock()
	if _, err := s.GetRelease(ctx, cfg.Namespace, cfg.ReleaseName); err == nil {
		return HelmRelease{}, ErrReleaseExists
	} else if !errorsIsNotFound(err) {
		return HelmRelease{}, err
	}

	_, _ = fmt.Fprintf(os.Stderr, "helm: locating chart %s@%s from %s\n",
		cfg.ChartName, cfg.ChartVersion, cfg.ChartRepo)
	ch, err := s.loadChart(cfg)
	if err != nil {
		return HelmRelease{}, fmt.Errorf("load chart %s@%s: %w", cfg.ChartName, cfg.ChartVersion, err)
	}
	_, _ = fmt.Fprintf(os.Stderr, "helm: installing release %s/%s\n", cfg.Namespace, cfg.ReleaseName)
	actionCfg, err := s.actionConfig(cfg.Namespace)
	if err != nil {
		return HelmRelease{}, err
	}
	inst := action.NewInstall(actionCfg)
	inst.ReleaseName = cfg.ReleaseName
	inst.Namespace = cfg.Namespace
	inst.CreateNamespace = true
	inst.Labels = ownedReleaseLabels(cfg, ReleaseModeInstalled)
	// Lab chicken-egg: make install-dpf-crds seeds DPF CRDs before the
	// chart exists. Without TakeOwnership Helm refuses those CRDs
	// ("invalid ownership metadata"). Same as helm install --take-ownership.
	inst.TakeOwnership = true
	if s.Timeout > 0 {
		inst.Timeout = s.Timeout
		inst.Wait = true
	}

	rel, err := inst.RunWithContext(ctx, ch, values)
	if err != nil {
		return HelmRelease{}, err
	}
	_, _ = fmt.Fprintf(os.Stderr, "helm: install complete %s/%s revision=%d\n",
		cfg.Namespace, cfg.ReleaseName, rel.Version)
	return helmReleaseFromSDK(rel), nil
}

func (s *SDKHelmClient) Upgrade(ctx context.Context, cfg InstallConfig, values map[string]any) (HelmRelease, error) {
	if err := s.guardMutation(cfg); err != nil {
		return HelmRelease{}, err
	}
	unlock := s.directCallUnlock(cfg)
	defer unlock()
	if _, err := s.ownedRelease(ctx, cfg); err != nil {
		return HelmRelease{}, err
	}

	ch, err := s.loadChart(cfg)
	if err != nil {
		return HelmRelease{}, err
	}
	actionCfg, err := s.actionConfig(cfg.Namespace)
	if err != nil {
		return HelmRelease{}, err
	}
	up := action.NewUpgrade(actionCfg)
	up.Namespace = cfg.Namespace
	up.Labels = ownedReleaseLabels(cfg, ReleaseModeInstalled)
	// Match Install: adopt cluster objects that predate this release
	// (seeded DPF CRDs, recovered annotations).
	up.TakeOwnership = true
	if s.Timeout > 0 {
		up.Timeout = s.Timeout
		up.Wait = true
	}

	rel, err := up.RunWithContext(ctx, cfg.ReleaseName, ch, values)
	if err != nil {
		return HelmRelease{}, err
	}
	return helmReleaseFromSDK(rel), nil
}

func (s *SDKHelmClient) Rollback(ctx context.Context, cfg InstallConfig, toVersion string) (HelmRelease, error) {
	if err := s.guardMutation(cfg); err != nil {
		return HelmRelease{}, err
	}
	unlock := s.directCallUnlock(cfg)
	defer unlock()
	if err := ValidateReleaseVersion(toVersion); err != nil {
		return HelmRelease{}, err
	}
	cur, err := s.ownedRelease(ctx, cfg)
	if err != nil {
		return HelmRelease{}, err
	}

	actionCfg, err := s.actionConfig(cfg.Namespace)
	if err != nil {
		return HelmRelease{}, err
	}
	hist := action.NewHistory(actionCfg)
	hist.Max = 256
	revs, err := hist.Run(cfg.ReleaseName)
	if err != nil {
		return HelmRelease{}, err
	}
	target, err := findRevisionByChartVersion(revs, toVersion)
	if err != nil {
		return HelmRelease{}, err
	}
	rb := action.NewRollback(actionCfg)
	rb.Version = target
	if s.Timeout > 0 {
		rb.Timeout = s.Timeout
		rb.Wait = true
	}
	if err := rb.Run(cfg.ReleaseName); err != nil {
		return HelmRelease{}, err
	}
	got, err := s.GetRelease(ctx, cfg.Namespace, cfg.ReleaseName)
	if err != nil {
		return HelmRelease{}, err
	}
	if got.Revision == cur.Revision {
		return got, fmt.Errorf("rollback did not advance revision")
	}
	return got, nil
}

func (s *SDKHelmClient) Uninstall(ctx context.Context, cfg InstallConfig) (HelmRelease, error) {
	if err := s.guardMutation(cfg); err != nil {
		return HelmRelease{}, err
	}
	unlock := s.directCallUnlock(cfg)
	defer unlock()
	rel, err := s.ownedRelease(ctx, cfg)
	if err != nil {
		return HelmRelease{}, err
	}
	if !ClassifyReleaseOwnership(rel).AllowsDelete() {
		return HelmRelease{}, ErrReleaseUnmanaged
	}
	actionCfg, err := s.actionConfig(cfg.Namespace)
	if err != nil {
		return HelmRelease{}, err
	}
	un := action.NewUninstall(actionCfg)
	un.Wait = s.Timeout > 0
	if s.Timeout > 0 {
		un.Timeout = s.Timeout
	}
	if _, err := un.Run(cfg.ReleaseName); err != nil {
		return HelmRelease{}, err
	}
	return rel, nil
}

// directCallUnlock locks only when tests set s.Locks for bare Install/Upgrade
// calls. Production leaves Locks nil so HelmInstaller/cleanup can hold
// defaultReleaseLocks without nesting.
func (s *SDKHelmClient) directCallUnlock(cfg InstallConfig) func() {
	if s == nil || s.Locks == nil {
		return func() {}
	}
	return s.Locks.acquire(releaseKey(cfg.Namespace, cfg.ReleaseName))
}

func (s *SDKHelmClient) guardMutation(cfg InstallConfig) error {
	if s == nil || s.RESTConfig == nil {
		return ErrHelmMutationNotConfigured
	}
	if len(cfg.HelmArgs) != 0 {
		return fmt.Errorf("helm execution arguments are not allowed")
	}
	if cfg.ReleaseOwner != ReleaseOwner {
		return fmt.Errorf("release owner is not this adapter")
	}
	if cfg.ReleaseName == "" || cfg.Namespace == "" || cfg.ChartName == "" || cfg.ChartVersion == "" {
		return fmt.Errorf("helm release identity is incomplete")
	}
	if strings.TrimSpace(s.ChartRoot) == "" && strings.TrimSpace(cfg.ChartRepo) == "" {
		return ErrHelmMutationNotConfigured
	}
	// Live charts must stay on the pinned allow-list. Local ChartRoot
	// (Kind probe charts) is exempt so disposable identities can exercise
	// the same Install/Upgrade path.
	if cfg.ChartName == NVIDIAChartName {
		if err := ValidateInstallConfig(cfg); err != nil {
			return err
		}
	}
	if IsKamajiConfig(cfg) {
		if err := ValidateKamajiInstallConfig(cfg); err != nil {
			return err
		}
	}
	return nil
}

func (s *SDKHelmClient) ownedRelease(ctx context.Context, cfg InstallConfig) (HelmRelease, error) {
	rel, err := s.GetRelease(ctx, cfg.Namespace, cfg.ReleaseName)
	if err != nil {
		return HelmRelease{}, err
	}
	if !rel.ManagedByAdapter() {
		return HelmRelease{}, ErrReleaseUnmanaged
	}
	return rel, nil
}

func (s *SDKHelmClient) loadChart(cfg InstallConfig) (*chart.Chart, error) {
	if root := strings.TrimSpace(s.ChartRoot); root != "" {
		dir := filepath.Join(root, cfg.ChartVersion)
		ch, err := loader.Load(dir)
		if err != nil {
			return nil, err
		}
		if ch.Metadata.Name != cfg.ChartName || ch.Metadata.Version != cfg.ChartVersion {
			return nil, fmt.Errorf("chart %s@%s does not match config", ch.Metadata.Name, ch.Metadata.Version)
		}
		return ch, nil
	}
	settings, err := writableHelmSettings()
	if err != nil {
		return nil, err
	}
	var chartPath string
	if registry.IsOCI(cfg.ChartRepo) {
		// Use ChartDownloader with an exported RegistryClient. Do not use
		// action.ChartPathOptions.LocateChart alone: its registryClient field
		// is unexported in helm v3.18 and is easy to leave nil ("missing
		// registry client"). This matches helm pull's OCI path (pkg/action/pull.go).
		chartPath, err = downloadOCIChart(cfg.ChartRepo, cfg.ChartVersion, settings)
	} else {
		pathClient := action.NewInstall(&action.Configuration{})
		pathClient.Version = cfg.ChartVersion
		pathClient.RepoURL = cfg.ChartRepo
		chartPath, err = pathClient.LocateChart(cfg.ChartName, settings)
	}
	if err != nil {
		return nil, err
	}
	ch, err := loader.Load(chartPath)
	if err != nil {
		return nil, err
	}
	if ch.Metadata.Name != cfg.ChartName {
		return nil, fmt.Errorf("resolved chart name %q, want %q", ch.Metadata.Name, cfg.ChartName)
	}
	return ch, nil
}

func downloadOCIChart(repo, version string, settings *cli.EnvSettings) (string, error) {
	regClient, err := newHelmRegistryClient(settings)
	if err != nil {
		return "", err
	}
	dest := filepath.Join(settings.RepositoryCache, "oci-charts")
	if err := os.MkdirAll(dest, 0o755); err != nil {
		return "", fmt.Errorf("oci chart cache %s: %w", dest, err)
	}
	dl := downloader.ChartDownloader{
		Out:     os.Stderr,
		Verify:  downloader.VerifyNever,
		Getters: getter.All(settings),
		Options: []getter.Option{
			getter.WithRegistryClient(regClient),
		},
		RegistryClient:   regClient,
		RepositoryConfig: settings.RepositoryConfig,
		RepositoryCache:  settings.RepositoryCache,
	}
	saved, _, err := dl.DownloadTo(repo, version, dest)
	if err != nil {
		return "", err
	}
	return saved, nil
}

func newHelmRegistryClient(settings *cli.EnvSettings) (*registry.Client, error) {
	regClient, err := registry.NewClient(
		registry.ClientOptDebug(settings.Debug),
		registry.ClientOptEnableCache(true),
		registry.ClientOptWriter(os.Stderr),
		registry.ClientOptCredentialsFile(settings.RegistryConfig),
	)
	if err != nil {
		return nil, fmt.Errorf("helm registry client: %w", err)
	}
	return regClient, nil
}

// writableHelmSettings points Helm cache/config at /tmp so LocateChart works
// in the distroless nonroot image (USER 65532). Default cli.New() uses
// /home/nonroot/.cache/helm, which does not exist and cannot be created,
// producing: open …/repository/…-index.yaml: no such file or directory.
func writableHelmSettings() (*cli.EnvSettings, error) {
	cacheHome := strings.TrimSpace(os.Getenv("HELM_CACHE_HOME"))
	if cacheHome == "" {
		cacheHome = "/tmp/helm/cache"
	}
	configHome := strings.TrimSpace(os.Getenv("HELM_CONFIG_HOME"))
	if configHome == "" {
		configHome = "/tmp/helm/config"
	}
	repoCache := filepath.Join(cacheHome, "repository")
	if err := os.MkdirAll(repoCache, 0o755); err != nil {
		return nil, fmt.Errorf("helm repository cache %s: %w", repoCache, err)
	}
	if err := os.MkdirAll(configHome, 0o755); err != nil {
		return nil, fmt.Errorf("helm config home %s: %w", configHome, err)
	}
	settings := cli.New()
	settings.RepositoryCache = repoCache
	settings.RepositoryConfig = filepath.Join(configHome, "repositories.yaml")
	settings.RegistryConfig = filepath.Join(configHome, "registry.json")
	return settings, nil
}

func (s *SDKHelmClient) actionConfig(namespace string) (*action.Configuration, error) {
	getter := &restConfigGetter{cfg: rest.CopyConfig(s.RESTConfig), namespace: namespace}
	actionCfg := new(action.Configuration)
	log := func(format string, v ...interface{}) {
		_, _ = fmt.Fprintf(os.Stderr, "helm: "+format+"\n", v...)
	}
	if err := actionCfg.Init(getter, namespace, "secret", log); err != nil {
		return nil, err
	}
	return actionCfg, nil
}

func ownedReleaseLabels(cfg InstallConfig, mode string) map[string]string {
	return map[string]string{
		ReleaseOwnerLabel: cfg.ReleaseOwner,
		ReleaseModeLabel:  mode,
	}
}

func helmReleaseFromSDK(rel *release.Release) HelmRelease {
	if rel == nil {
		return HelmRelease{}
	}
	out := HelmRelease{
		Name:      rel.Name,
		Namespace: rel.Namespace,
		Revision:  rel.Version,
		Status:    rel.Info.Status.String(),
		Labels:    map[string]string{},
	}
	for k, v := range rel.Labels {
		out.Labels[k] = v
	}
	if rel.Chart != nil && rel.Chart.Metadata != nil {
		out.ChartName = rel.Chart.Metadata.Name
		out.ChartVersion = rel.Chart.Metadata.Version
	}
	return out
}

func findRevisionByChartVersion(revs []*release.Release, chartVersion string) (int, error) {
	for i := len(revs) - 1; i >= 0; i-- {
		rel := revs[i]
		if rel == nil || rel.Chart == nil || rel.Chart.Metadata == nil {
			continue
		}
		if versionsEqual(rel.Chart.Metadata.Version, chartVersion) {
			return rel.Version, nil
		}
	}
	return 0, fmt.Errorf("no revision with chart version %s", chartVersion)
}

// restConfigGetter adapts controller-runtime's *rest.Config to Helm's
// RESTClientGetter without reading kubeconfig from disk.
type restConfigGetter struct {
	cfg       *rest.Config
	namespace string
}

func (g *restConfigGetter) ToRESTConfig() (*rest.Config, error) {
	if g == nil || g.cfg == nil {
		return nil, fmt.Errorf("rest config is required")
	}
	return rest.CopyConfig(g.cfg), nil
}

func (g *restConfigGetter) ToDiscoveryClient() (discovery.CachedDiscoveryInterface, error) {
	cfg, err := g.ToRESTConfig()
	if err != nil {
		return nil, err
	}
	dc, err := discovery.NewDiscoveryClientForConfig(cfg)
	if err != nil {
		return nil, err
	}
	return memory.NewMemCacheClient(dc), nil
}

func (g *restConfigGetter) ToRESTMapper() (meta.RESTMapper, error) {
	dc, err := g.ToDiscoveryClient()
	if err != nil {
		return nil, err
	}
	return restmapper.NewDeferredDiscoveryRESTMapper(dc), nil
}

func (g *restConfigGetter) ToRawKubeConfigLoader() clientcmd.ClientConfig {
	ns := g.namespace
	if ns == "" {
		ns = "default"
	}
	return clientcmd.NewDefaultClientConfig(clientcmdapi.Config{}, &clientcmd.ConfigOverrides{
		Context: clientcmdapi.Context{Namespace: ns},
	})
}
