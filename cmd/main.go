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

package main

import (
	"context"
	"crypto/tls"
	"flag"
	"os"
	"path/filepath"
	"strings"

	// Import all Kubernetes client auth plugins (e.g. Azure, GCP, OIDC, etc.)
	// to ensure that exec-entrypoint and run can make use of them.
	_ "k8s.io/client-go/plugin/pkg/client/auth"

	corev1 "k8s.io/api/core/v1"
	metav1 "k8s.io/apimachinery/pkg/apis/meta/v1"
	"k8s.io/apimachinery/pkg/apis/meta/v1/unstructured"
	"k8s.io/apimachinery/pkg/runtime"
	"k8s.io/apimachinery/pkg/runtime/schema"
	utilruntime "k8s.io/apimachinery/pkg/util/runtime"
	"k8s.io/client-go/discovery"
	clientgoscheme "k8s.io/client-go/kubernetes/scheme"
	ctrl "sigs.k8s.io/controller-runtime"
	"sigs.k8s.io/controller-runtime/pkg/client"
	"sigs.k8s.io/controller-runtime/pkg/healthz"
	"sigs.k8s.io/controller-runtime/pkg/log/zap"
	"sigs.k8s.io/controller-runtime/pkg/manager"
	"sigs.k8s.io/controller-runtime/pkg/metrics/filters"
	metricsserver "sigs.k8s.io/controller-runtime/pkg/metrics/server"
	"sigs.k8s.io/controller-runtime/pkg/webhook"

	"github.com/sknrao/opi-nvidia-dpf-adapter/pkg/dataplane"
	"github.com/sknrao/opi-nvidia-dpf-adapter/pkg/lifecycle"
	"github.com/sknrao/opi-nvidia-dpf-adapter/pkg/mapping"
	"github.com/sknrao/opi-nvidia-dpf-adapter/pkg/nodelabel"
	"github.com/sknrao/opi-nvidia-dpf-adapter/pkg/translation"
	// +kubebuilder:scaffold:imports
)

var (
	scheme   = runtime.NewScheme()
	setupLog = ctrl.Log.WithName("setup")
)

func init() {
	utilruntime.Must(clientgoscheme.AddToScheme(scheme))

	// +kubebuilder:scaffold:scheme
}

// nolint:gocyclo
func main() {
	var metricsAddr string
	var metricsCertPath, metricsCertName, metricsCertKey string
	var webhookCertPath, webhookCertName, webhookCertKey string
	var enableLeaderElection bool
	var probeAddr string
	var secureMetrics bool
	var enableHTTP2 bool
	var tlsOpts []func(*tls.Config)
	var mappingDir string
	flag.StringVar(&metricsAddr, "metrics-bind-address", "0", "The address the metrics endpoint binds to. "+
		"Use :8443 for HTTPS or :8080 for HTTP, or leave as 0 to disable the metrics service.")
	flag.StringVar(&probeAddr, "health-probe-bind-address", ":8081", "The address the probe endpoint binds to.")
	flag.StringVar(&mappingDir, "mapping-dir", "config/mappings",
		"Directory of FieldMapping YAML documents that drive OPI→DPF translation.")
	flag.BoolVar(&enableLeaderElection, "leader-elect", false,
		"Enable leader election for controller manager. "+
			"Enable this when running multiple replicas so only one writes the same DpuOperatorConfig.")
	flag.BoolVar(&secureMetrics, "metrics-secure", true,
		"If set, the metrics endpoint is served securely via HTTPS. Use --metrics-secure=false to use HTTP instead.")
	flag.StringVar(&webhookCertPath, "webhook-cert-path", "", "The directory that contains the webhook certificate.")
	flag.StringVar(&webhookCertName, "webhook-cert-name", "tls.crt", "The name of the webhook certificate file.")
	flag.StringVar(&webhookCertKey, "webhook-cert-key", "tls.key", "The name of the webhook key file.")
	flag.StringVar(&metricsCertPath, "metrics-cert-path", "",
		"The directory that contains the metrics server certificate.")
	flag.StringVar(&metricsCertName, "metrics-cert-name", "tls.crt", "The name of the metrics server certificate file.")
	flag.StringVar(&metricsCertKey, "metrics-cert-key", "tls.key", "The name of the metrics server key file.")
	flag.BoolVar(&enableHTTP2, "enable-http2", false,
		"If set, HTTP/2 will be enabled for the metrics and webhook servers")
	// A3: the manager owns the hardware VSP DaemonSet when this is set. Off by
	// default, so kustomize keeps owning it until the lab switches over.
	var manageVSP bool
	var vspImage, vspNamespace, vspFlavor, vspBFBURL, vspPCIVendor string
	var vspPullPolicy, vspNodeSelector string
	var vspHealthPort int
	var vspHostNetwork bool
	flag.BoolVar(&manageVSP, "manage-vsp-daemonset", false,
		"Create and repair the hardware VSP DaemonSet for vendor=nvidia. Requires --vsp-image.")
	flag.StringVar(&vspImage, "vsp-image", os.Getenv("VSP_IMAGE"),
		"VSP image. Required with --manage-vsp-daemonset. Defaults to $VSP_IMAGE.")
	flag.StringVar(&vspNamespace, "vsp-namespace", os.Getenv("POD_NAMESPACE"),
		"Namespace for the VSP DaemonSet. Defaults to the manager's namespace.")
	flag.StringVar(&vspFlavor, "vsp-flavor", "", "Provisioning flavor stamped on the host DataProcessingUnit.")
	flag.StringVar(&vspBFBURL, "vsp-bfb-url", "",
		"Firmware bundle URL for the VSP. Empty uses the bundle pinned for the DPF release.")
	flag.StringVar(&vspPCIVendor, "vsp-pci-vendor", "nvidia", "PCI vendor the VSP inventories on mixed hosts.")
	flag.IntVar(&vspHealthPort, "vsp-health-port", 18082,
		"VSP health probe port. Must not collide with dpu-daemon's :8082 under hostNetwork.")
	flag.BoolVar(&vspHostNetwork, "vsp-host-network", true, "Run the VSP on the host network.")
	flag.StringVar(&vspPullPolicy, "vsp-image-pull-policy", "IfNotPresent", "Image pull policy for the VSP.")
	flag.StringVar(&vspNodeSelector, "vsp-node-selector", "hardware.opiproject.org/profile=nvidia-bluefield",
		"Node label selector for the VSP, as key=value.")
	var dpuGateCluster, dpuGateNamespace, dpuGateFlavor string
	flag.StringVar(&dpuGateCluster, "dpu-gate-cluster", "",
		"DPUCluster that must report status.phase Ready before the labeler sets dpu=true. Empty disables the gate.")
	flag.StringVar(&dpuGateNamespace, "dpu-gate-namespace", "dpf-operator-system",
		"Namespace of the DPUCluster and the flavor for the dpu=true gate.")
	flag.StringVar(&dpuGateFlavor, "dpu-gate-flavor", "",
		"DPUFlavor that must exist before the labeler sets dpu=true. Empty skips the check.")
	// H1: LCM installs/adopts Kamaji then ensures a Kamaji DPUCluster.
	var ensureDPUCluster bool
	var dpuClusterName, dpuClusterNamespace, dpuClusterVIP, dpuClusterBridge string
	var dpuClusterStorageClass string
	var dpuClusterVRRPID int
	flag.BoolVar(&ensureDPUCluster, "ensure-dpu-cluster", false,
		"Install/adopt pinned Kamaji and create the default Kamaji DPUCluster. Requires --dpu-cluster-vip and --dpu-cluster-bridge.")
	flag.StringVar(&dpuClusterName, "dpu-cluster-name", "dpu-cluster-1",
		"Name of the DPUCluster created when --ensure-dpu-cluster is set.")
	flag.StringVar(&dpuClusterNamespace, "dpu-cluster-namespace", "dpf-operator-system",
		"Namespace of the DPUCluster created when --ensure-dpu-cluster is set.")
	flag.StringVar(&dpuClusterVIP, "dpu-cluster-vip", "",
		"Keepalived VIP for the Kamaji DPUCluster. Required with --ensure-dpu-cluster.")
	flag.StringVar(&dpuClusterBridge, "dpu-cluster-bridge", "",
		"Keepalived interface/bridge for the Kamaji DPUCluster. Required with --ensure-dpu-cluster.")
	flag.IntVar(&dpuClusterVRRPID, "dpu-cluster-vrrp-id", 126,
		"Keepalived virtualRouterID for the Kamaji DPUCluster.")
	flag.StringVar(&dpuClusterStorageClass, "kamaji-storage-class", "local-path",
		"StorageClass for Kamaji etcd PVC when --ensure-dpu-cluster installs Kamaji.")
	opts := zap.Options{
		Development: true,
	}
	opts.BindFlags(flag.CommandLine)
	flag.Parse()

	ctrl.SetLogger(zap.New(zap.UseFlagOptions(&opts)))

	// if the enable-http2 flag is false (the default), http/2 should be disabled
	// due to its vulnerabilities. More specifically, disabling http/2 will
	// prevent from being vulnerable to the HTTP/2 Stream Cancellation and
	// Rapid Reset CVEs. For more information see:
	// - https://github.com/advisories/GHSA-qppj-fm5r-hxr3
	// - https://github.com/advisories/GHSA-4374-p667-p6c8
	disableHTTP2 := func(c *tls.Config) {
		setupLog.Info("Disabling HTTP/2")
		c.NextProtos = []string{"http/1.1"}
	}

	if !enableHTTP2 {
		tlsOpts = append(tlsOpts, disableHTTP2)
	}

	// Initial webhook TLS options
	webhookTLSOpts := tlsOpts
	webhookServerOptions := webhook.Options{
		TLSOpts: webhookTLSOpts,
	}

	if len(webhookCertPath) > 0 {
		setupLog.Info("Initializing webhook certificate watcher using provided certificates",
			"webhook-cert-path", webhookCertPath, "webhook-cert-name", webhookCertName, "webhook-cert-key", webhookCertKey)

		webhookServerOptions.CertDir = webhookCertPath
		webhookServerOptions.CertName = webhookCertName
		webhookServerOptions.KeyName = webhookCertKey
	}

	webhookServer := webhook.NewServer(webhookServerOptions)

	// Metrics endpoint is enabled in 'config/default/kustomization.yaml'. The Metrics options configure the server.
	// More info:
	// - https://pkg.go.dev/sigs.k8s.io/controller-runtime@v0.24.1/pkg/metrics/server
	// - https://book.kubebuilder.io/reference/metrics.html
	metricsServerOptions := metricsserver.Options{
		BindAddress:   metricsAddr,
		SecureServing: secureMetrics,
		TLSOpts:       tlsOpts,
	}

	if secureMetrics {
		// FilterProvider is used to protect the metrics endpoint with authn/authz.
		// These configurations ensure that only authorized users and service accounts
		// can access the metrics endpoint. The RBAC are configured in 'config/rbac/kustomization.yaml'. More info:
		// https://pkg.go.dev/sigs.k8s.io/controller-runtime@v0.24.1/pkg/metrics/filters#WithAuthenticationAndAuthorization
		metricsServerOptions.FilterProvider = filters.WithAuthenticationAndAuthorization
	}

	// If the certificate is not specified, controller-runtime will automatically
	// generate self-signed certificates for the metrics server. While convenient for development and testing,
	// this setup is not recommended for production.
	//
	// TODO(user): If you enable certManager, uncomment the following lines:
	// - [METRICS-WITH-CERTS] at config/default/kustomization.yaml to generate and use certificates
	// managed by cert-manager for the metrics server.
	// - [PROMETHEUS-WITH-CERTS] at config/prometheus/kustomization.yaml for TLS certification.
	if len(metricsCertPath) > 0 {
		setupLog.Info("Initializing metrics certificate watcher using provided certificates",
			"metrics-cert-path", metricsCertPath, "metrics-cert-name", metricsCertName, "metrics-cert-key", metricsCertKey)

		metricsServerOptions.CertDir = metricsCertPath
		metricsServerOptions.CertName = metricsCertName
		metricsServerOptions.KeyName = metricsCertKey
	}

	mgr, err := ctrl.NewManager(ctrl.GetConfigOrDie(), ctrl.Options{
		Scheme:                 scheme,
		Metrics:                metricsServerOptions,
		WebhookServer:          webhookServer,
		HealthProbeBindAddress: probeAddr,
		LeaderElection:         enableLeaderElection,
		LeaderElectionID:       "9ab915d2.opi.nvidia.com",
		Client: client.Options{
			Cache: &client.CacheOptions{
				DisableFor: []client.Object{&corev1.Secret{}},
			},
		},
		// LeaderElectionReleaseOnCancel defines if the leader should step down voluntarily
		// when the Manager ends. This requires the binary to immediately end when the
		// Manager is stopped, otherwise, this setting is unsafe. Setting this significantly
		// speeds up voluntary leader transitions as the new leader don't have to wait
		// LeaseDuration time first.
		//
		// In the default scaffold provided, the program ends immediately after
		// the manager stops, so would be fine to enable this option. However,
		// if you are doing or is intended to do any operation such as perform cleanups
		// after the manager stops then its usage might be unsafe.
		LeaderElectionReleaseOnCancel: true,
	})
	if err != nil {
		setupLog.Error(err, "Failed to start manager")
		os.Exit(1)
	}

	specs, err := mapping.LoadDir(mappingDir)
	if err != nil {
		setupLog.Error(err, "Failed to load FieldMapping documents", "mapping-dir", mappingDir)
		os.Exit(1)
	}
	// Translation watches DpuOperatorConfig and CRDs so a source created
	// while the LCM Helm install is still creating DPF APIs is requeued
	// when VendorOperatorReady flips or a target CRD is served. Both types
	// have to be in the scheme before those watches are registered.
	registerUnstructured(scheme, lifecycle.DpuOperatorConfigGVK)
	registerUnstructured(scheme, schema.GroupVersionKind{
		Group: "apiextensions.k8s.io", Version: "v1", Kind: "CustomResourceDefinition",
	})
	for _, spec := range specs {
		registerUnstructured(scheme, spec.Source.GVK())
		for _, emit := range spec.Emit {
			registerUnstructured(scheme, emit.Target.GVK())
		}
		rec := &translation.Reconciler{
			Client:           mgr.GetClient(),
			Scheme:           mgr.GetScheme(),
			Spec:             spec,
			TargetsInstalled: translation.MapperTargetsInstalled(mgr.GetRESTMapper()),
		}
		if err := rec.SetupWithManager(mgr); err != nil {
			setupLog.Error(err, "Failed to create controller", "mapping", spec.Metadata.Name, "kind", spec.Source.Kind)
			os.Exit(1)
		}
		setupLog.Info("Registered mapping", "name", spec.Metadata.Name, "source", spec.Source.Kind, "emits", len(spec.Emit))
	}

	// Lifecycle Manager (Hybrid pattern): watch DpuOperatorConfig and run
	// EnsureInstalled. SDKHelmClient observes Helm storage through
	// uncached list/get (Secrets are DisableFor) and installs/upgrades the
	// pinned dpf-operator chart from NGC via the Helm Go SDK.
	// Missing Helm storage falls back to DetectingInstaller; no CLI.
	registerUnstructured(scheme, lifecycle.DpuOperatorConfigGVK)
	registerUnstructured(scheme, lifecycle.VendorProviderGVK)
	// H1: DPUCluster watch for recreate-on-delete (CRD may appear after DPF install).
	registerUnstructured(scheme, schema.GroupVersionKind{
		Group: "provisioning.dpu.nvidia.com", Version: "v1alpha1", Kind: "DPUCluster",
	})
	dc, err := discovery.NewDiscoveryClientForConfig(mgr.GetConfig())
	if err != nil {
		setupLog.Error(err, "Failed to create discovery client")
		os.Exit(1)
	}
	var vspParams *lifecycle.VSPDaemonSetParams
	if manageVSP {
		if vspImage == "" {
			setupLog.Error(nil, "--manage-vsp-daemonset needs --vsp-image")
			os.Exit(1)
		}
		key, value, ok := strings.Cut(vspNodeSelector, "=")
		if !ok || key == "" {
			setupLog.Error(nil, "--vsp-node-selector must be key=value", "value", vspNodeSelector)
			os.Exit(1)
		}
		ns := vspNamespace
		if ns == "" {
			ns = "opi-nvidia-dpf-adapter-system"
		}
		if vspBFBURL == "" {
			vspBFBURL = lifecycle.DefaultBFBURL
		}
		vspParams = &lifecycle.VSPDaemonSetParams{
			Namespace:       ns,
			Image:           vspImage,
			ImagePullPolicy: corev1.PullPolicy(vspPullPolicy),
			HostNetwork:     vspHostNetwork,
			HealthPort:      int32(vspHealthPort),
			PCIVendor:       vspPCIVendor,
			Flavor:          vspFlavor,
			BFBURL:          vspBFBURL,
			NodeSelector:    map[string]string{key: value},
		}
		setupLog.Info("Manager owns the hardware VSP DaemonSet", "namespace", ns, "image", vspImage)
	}
	var dpuClusterParams *lifecycle.DPUClusterParams
	if ensureDPUCluster {
		if dpuClusterVIP == "" || dpuClusterBridge == "" {
			setupLog.Error(nil, "--ensure-dpu-cluster needs --dpu-cluster-vip and --dpu-cluster-bridge")
			os.Exit(1)
		}
		dpuClusterParams = &lifecycle.DPUClusterParams{
			Enabled:      true,
			Name:         dpuClusterName,
			Namespace:    dpuClusterNamespace,
			VIP:          dpuClusterVIP,
			Bridge:       dpuClusterBridge,
			VRRPID:       int32(dpuClusterVRRPID),
			StorageClass: dpuClusterStorageClass,
		}
		setupLog.Info("Manager ensures Kamaji DPUCluster",
			"name", dpuClusterName, "namespace", dpuClusterNamespace,
			"vip", dpuClusterVIP, "bridge", dpuClusterBridge)
	}
	if err := (&lifecycle.LifecycleManager{
		Client:       mgr.GetClient(),
		Scheme:       mgr.GetScheme(),
		Discovery:    dc,
		Helm:         lifecycle.NewSDKHelmClient(mgr.GetClient(), mgr.GetConfig()),
		VSPDaemonSet: vspParams,
		DPUCluster:   dpuClusterParams,
	}).SetupWithManager(mgr); err != nil {
		setupLog.Error(err, "Failed to create controller", "controller", "LifecycleManager")
		os.Exit(1)
	}
	setupLog.Info("Registered Lifecycle Manager", "watches", lifecycle.DpuOperatorConfigGVK.Kind)
	// A2: copy NFD's DPU feature label onto the bare dpu=true that dpu-daemon selects.
	labeler := &nodelabel.DpuLabeler{Client: mgr.GetClient()}
	if dpuGateCluster != "" {
		labeler.Gate = &nodelabel.DpuGate{
			ClusterName:      dpuGateCluster,
			ClusterNamespace: dpuGateNamespace,
			FlavorName:       dpuGateFlavor,
		}
	}
	if err := labeler.SetupWithManager(mgr); err != nil {
		setupLog.Error(err, "Failed to create controller", "controller", "DpuLabeler")
		os.Exit(1)
	}
	ensureGVK(scheme, schema.GroupVersionKind{Group: "provisioning.dpu.nvidia.com", Version: "v1alpha1", Kind: "DPU"})
	ensureGVK(scheme, schema.GroupVersionKind{Group: "svc.dpu.nvidia.com", Version: "v1alpha1", Kind: "DPUServiceInterface"})
	ensureGVK(scheme, schema.GroupVersionKind{Group: "svc.dpu.nvidia.com", Version: "v1alpha1", Kind: "DPUServiceChain"})
	ensureGVK(scheme, schema.GroupVersionKind{Group: "config.openshift.io", Version: "v1", Kind: "ServiceFunctionChain"})
	if err := (&dataplane.DefaultChainReconciler{Client: mgr.GetClient()}).SetupWithManager(mgr); err != nil {
		setupLog.Error(err, "Failed to create controller", "controller", "default-chain")
		os.Exit(1)
	}
	// Register VendorProvider/nvidia as soon as the manager is elected so
	// dpu-operator can see Available without waiting for a config reconcile.
	if err := mgr.Add(manager.RunnableFunc(func(ctx context.Context) error {
		if err := lifecycle.EnsureVendorProviderNVIDIA(ctx, mgr.GetClient()); err != nil {
			setupLog.Error(err, "initial VendorProvider/nvidia ensure")
		}
		return nil
	})); err != nil {
		setupLog.Error(err, "Failed to add VendorProvider registrant")
		os.Exit(1)
	}
	// Registering the webhook adds the server to the manager, and that server
	// refuses to start without tls.crt. The default install leaves the webhook
	// patch commented out, so skip registration until the certs are mounted.
	if webhookCertificatesPresent(webhookCertPath, webhookCertName, webhookCertKey) {
		if err := lifecycle.SetupDpuOperatorConfigWebhook(mgr); err != nil {
			setupLog.Error(err, "Failed to create webhook", "webhook", "DpuOperatorConfig")
			os.Exit(1)
		}
	} else {
		setupLog.Info("DpuOperatorConfig webhook not registered; serving certificates are not mounted")
	}
	// +kubebuilder:scaffold:builder

	if err := mgr.AddHealthzCheck("healthz", healthz.Ping); err != nil {
		setupLog.Error(err, "Failed to set up health check")
		os.Exit(1)
	}
	if err := mgr.AddReadyzCheck("readyz", healthz.Ping); err != nil {
		setupLog.Error(err, "Failed to set up ready check")
		os.Exit(1)
	}

	setupLog.Info("Starting manager")
	if err := mgr.Start(ctrl.SetupSignalHandler()); err != nil {
		setupLog.Error(err, "Failed to run manager")
		os.Exit(1)
	}
}

func webhookCertificatesPresent(certDir, certName, certKey string) bool {
	if certDir == "" {
		certDir = filepath.Join(os.TempDir(), "k8s-webhook-server", "serving-certs")
	}
	if certName == "" {
		certName = "tls.crt"
	}
	if certKey == "" {
		certKey = "tls.key"
	}
	_, crtErr := os.Stat(filepath.Join(certDir, certName))
	_, keyErr := os.Stat(filepath.Join(certDir, certKey))
	return crtErr == nil && keyErr == nil
}

func ensureGVK(s *runtime.Scheme, gvk schema.GroupVersionKind) {
	if s.Recognizes(gvk) {
		return
	}
	registerUnstructured(s, gvk)
}

func registerUnstructured(s *runtime.Scheme, gvk schema.GroupVersionKind) {
	s.AddKnownTypeWithName(gvk, &unstructured.Unstructured{})
	s.AddKnownTypeWithName(gvk.GroupVersion().WithKind(gvk.Kind+"List"), &unstructured.UnstructuredList{})
	metav1.AddToGroupVersion(s, gvk.GroupVersion())
}
