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
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"fmt"

	appsv1 "k8s.io/api/apps/v1"
	corev1 "k8s.io/api/core/v1"
	apierrors "k8s.io/apimachinery/pkg/api/errors"
	"k8s.io/apimachinery/pkg/api/resource"
	metav1 "k8s.io/apimachinery/pkg/apis/meta/v1"
	"k8s.io/apimachinery/pkg/apis/meta/v1/unstructured"
	"k8s.io/apimachinery/pkg/types"
	"k8s.io/apimachinery/pkg/util/intstr"
	"sigs.k8s.io/controller-runtime/pkg/client"
)

const (
	// VSPDaemonSetName matches the name the hardware overlay gives the hardware VSP
	// (namePrefix + nvidia-vsp), so switching the manager on updates that object
	// in place instead of creating a second VSP.
	VSPDaemonSetName = "opi-nvidia-dpf-adapter-nvidia-vsp"
	// VSPServiceAccount matches config/default namePrefix + config/vsp/rbac.yaml
	// name (nvidia-vsp). The manager creates the DaemonSet outside kustomize, so
	// it must use the already-prefixed ServiceAccount name.
	VSPServiceAccount = "opi-nvidia-dpf-adapter-nvidia-vsp"
	// VSPSpecHashAnnotation records the hash of the spec this manager wrote.
	VSPSpecHashAnnotation = "opi.nvidia.com/vsp-spec-sha256"

	vspSocketHostPath    = "/var/run/dpu-daemon"
	vspDefaultHealthPort = 18082
)

// VSPDaemonSetParams are the hardware settings that the hardware overlay patches
// into config/vsp/daemonset.yaml (overlays/hardware/pci-patch.yaml). When the
// manager owns the DaemonSet it renders the same shape from these values.
type VSPDaemonSetParams struct {
	// Namespace is where the DaemonSet and the VSP service account live.
	Namespace string
	// Image is the VSP image. It is the manager image unless overridden.
	Image string
	// ImagePullPolicy defaults to IfNotPresent.
	ImagePullPolicy corev1.PullPolicy
	// HostNetwork lets the VSP answer on the node address that dpu-daemon dials.
	HostNetwork bool
	// HealthPort is the VSP health probe port. Zero means 18082, because
	// dpu-daemon already binds host :8082 under hostNetwork.
	HealthPort int32
	// PCIVendor restricts inventory on mixed-vendor hosts (for example nvidia).
	PCIVendor string
	// Flavor is the provisioning flavor stamped on the host DataProcessingUnit.
	Flavor string
	// BFBURL is the firmware bundle URL.
	BFBURL string
	// NodeSelector is the enrollment label, for example
	// hardware.opiproject.org/profile=nvidia-bluefield.
	NodeSelector map[string]string
}

// HardwareVSPDaemonSet renders the hardware VSP DaemonSet. It must match the
// hardware overlay output; TestHardwareVSPDaemonSetMatchesLabOverlay enforces that.
func HardwareVSPDaemonSet(p VSPDaemonSetParams) *appsv1.DaemonSet {
	port := p.HealthPort
	if port == 0 {
		port = vspDefaultHealthPort
	}
	pull := p.ImagePullPolicy
	if pull == "" {
		pull = corev1.PullIfNotPresent
	}
	healthPort := intstr.FromString("health")

	args := []string{"--pci"}
	if p.PCIVendor != "" {
		args = append(args, "--pci-vendor="+p.PCIVendor)
	}
	if p.Flavor != "" {
		args = append(args, "--flavor="+p.Flavor)
	}
	args = append(args,
		"--metrics-bind-address=0",
		fmt.Sprintf("--health-probe-bind-address=:%d", port),
	)

	env := []corev1.EnvVar{{
		Name:      "NODE_NAME",
		ValueFrom: &corev1.EnvVarSource{FieldRef: &corev1.ObjectFieldSelector{FieldPath: "spec.nodeName"}},
	}}
	if p.BFBURL != "" {
		env = append(env, corev1.EnvVar{Name: "DPU_BFB_URL", Value: p.BFBURL})
	}

	labels := map[string]string{
		"app.kubernetes.io/name":      "opi-nvidia-dpf-adapter",
		"app.kubernetes.io/component": "vsp",
	}
	rootUID := int64(0)
	runAsRoot := false
	privileged := true
	readOnly := true
	hostPathDir := corev1.HostPathDirectoryOrCreate
	hostPathSys := corev1.HostPathDirectory
	hostNet := p.HostNetwork

	return &appsv1.DaemonSet{
		ObjectMeta: metav1.ObjectMeta{
			Name:      VSPDaemonSetName,
			Namespace: p.Namespace,
			Labels:    labels,
		},
		Spec: appsv1.DaemonSetSpec{
			Selector: &metav1.LabelSelector{MatchLabels: map[string]string{
				"app.kubernetes.io/component": "vsp",
			}},
			Template: corev1.PodTemplateSpec{
				ObjectMeta: metav1.ObjectMeta{Labels: labels},
				Spec: corev1.PodSpec{
					ServiceAccountName: VSPServiceAccount,
					HostNetwork:        hostNet,
					NodeSelector:       p.NodeSelector,
					Tolerations:        []corev1.Toleration{{Operator: corev1.TolerationOpExists}},
					SecurityContext: &corev1.PodSecurityContext{
						RunAsNonRoot:   &runAsRoot,
						RunAsUser:      &rootUID,
						FSGroup:        &rootUID,
						SeccompProfile: &corev1.SeccompProfile{Type: corev1.SeccompProfileTypeRuntimeDefault},
					},
					Containers: []corev1.Container{{
						Name:            "vsp",
						Image:           p.Image,
						ImagePullPolicy: pull,
						Command:         []string{"/vsp"},
						Args:            args,
						Env:             env,
						Ports: []corev1.ContainerPort{{
							Name:          "health",
							ContainerPort: port,
							Protocol:      corev1.ProtocolTCP,
						}},
						LivenessProbe: &corev1.Probe{
							ProbeHandler:        corev1.ProbeHandler{HTTPGet: &corev1.HTTPGetAction{Path: "/healthz", Port: healthPort}},
							InitialDelaySeconds: 10,
							PeriodSeconds:       20,
						},
						ReadinessProbe: &corev1.Probe{
							ProbeHandler:        corev1.ProbeHandler{HTTPGet: &corev1.HTTPGetAction{Path: "/readyz", Port: healthPort}},
							InitialDelaySeconds: 5,
							PeriodSeconds:       10,
						},
						SecurityContext: &corev1.SecurityContext{
							Privileged:             &privileged,
							ReadOnlyRootFilesystem: &readOnly,
							RunAsUser:              &rootUID,
							RunAsNonRoot:           &runAsRoot,
						},
						VolumeMounts: []corev1.VolumeMount{
							{Name: "grpc-socket", MountPath: vspSocketHostPath},
							{Name: "sys", MountPath: "/sys", ReadOnly: true},
						},
						Resources: corev1.ResourceRequirements{
							Limits: corev1.ResourceList{
								corev1.ResourceCPU:    mustQuantity("200m"),
								corev1.ResourceMemory: mustQuantity("128Mi"),
							},
							Requests: corev1.ResourceList{
								corev1.ResourceCPU:    mustQuantity("10m"),
								corev1.ResourceMemory: mustQuantity("32Mi"),
							},
						},
					}},
					Volumes: []corev1.Volume{
						{Name: "grpc-socket", VolumeSource: corev1.VolumeSource{HostPath: &corev1.HostPathVolumeSource{
							Path: vspSocketHostPath, Type: &hostPathDir,
						}}},
						{Name: "sys", VolumeSource: corev1.VolumeSource{HostPath: &corev1.HostPathVolumeSource{
							Path: "/sys", Type: &hostPathSys,
						}}},
					},
				},
			},
		},
	}
}

func mustQuantity(s string) resource.Quantity { return resource.MustParse(s) }

// EnsureVSPDaemonSet creates or updates the hardware VSP DaemonSet and makes
// the DpuOperatorConfig its owner. Deleting the config then garbage-collects
// the DaemonSet. Updates are skipped when the rendered spec hash is unchanged,
// so the API server's defaulting does not cause a write on every reconcile.
func EnsureVSPDaemonSet(
	ctx context.Context, c client.Client, owner *unstructured.Unstructured, p VSPDaemonSetParams,
) error {
	desired := HardwareVSPDaemonSet(p)
	raw, err := json.Marshal(desired.Spec)
	if err != nil {
		return fmt.Errorf("hash VSP spec: %w", err)
	}
	sum := sha256.Sum256(raw)
	hash := hex.EncodeToString(sum[:])
	desired.Annotations = map[string]string{VSPSpecHashAnnotation: hash}
	isController := true
	desired.OwnerReferences = []metav1.OwnerReference{{
		APIVersion: DpuOperatorConfigGVK.GroupVersion().String(),
		Kind:       DpuOperatorConfigGVK.Kind,
		Name:       owner.GetName(),
		UID:        owner.GetUID(),
		Controller: &isController,
	}}

	key := types.NamespacedName{Namespace: p.Namespace, Name: VSPDaemonSetName}
	existing := &appsv1.DaemonSet{}
	err = c.Get(ctx, key, existing)
	if apierrors.IsNotFound(err) {
		return c.Create(ctx, desired)
	}
	if err != nil {
		return err
	}
	if existing.Annotations[VSPSpecHashAnnotation] == hash && len(existing.OwnerReferences) > 0 {
		return nil
	}
	existing.Spec = desired.Spec
	existing.Annotations = desired.Annotations
	existing.OwnerReferences = desired.OwnerReferences
	return c.Update(ctx, existing)
}
