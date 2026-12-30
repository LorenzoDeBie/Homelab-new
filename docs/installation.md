# Installation Guide

> To rebuild the existing cluster, follow the [rebuild runbook](rebuild.md) instead. The steps below start
> with an empty etcd.

This guide walks through the complete installation process for the homelab Kubernetes cluster. The installation is divided into three phases:

1. **Infrastructure**: Provision Talos VM and bootstrap the cluster
2. **Core Platform**: Install CNI, ArgoCD, and configure GitOps
3. **Applications**: Deploy all applications via ArgoCD

## Table of Contents

- [Phase 1: Infrastructure Setup](#phase-1-infrastructure-setup)
- [Phase 2: Core Platform Bootstrap](#phase-2-core-platform-bootstrap)
- [Phase 3: Application Deployment](#phase-3-application-deployment)
- [Post-Installation](#post-installation)

## Phase 1: Infrastructure Setup

### 1.1 Clone the Repository

```bash
git clone https://github.com/YOUR_USERNAME/homelab.git
cd homelab
```

### 1.2 Set Up 1Password

All secrets are in 1Password. Create a vault for the homelab, and a service account that can only read that
vault. Save the token of the service account in another vault. See [Secrets](secrets.md).

### 1.3 Configure Terraform Variables

```bash
cd terraform/proxmox

# The Proxmox address and the VMs
vim prod.tfvars

# The Proxmox login
export PM_API_TOKEN_ID='terraform@pve!terraform' PM_API_TOKEN_SECRET=...
```

### 1.4 Upload the Talos ISO

1. Go to [Talos Factory](https://factory.talos.dev), and choose the version, `nocloud`, `amd64` and the
   `qemu-guest-agent` extension.
2. Upload the ISO to a Proxmox storage that every host can reach.
3. Set `talos_iso_path` in `prod.tfvars`.

### 1.5 Provision the VM

```bash
cd terraform/proxmox

# Initialize Terraform
terraform init -backend-config=prod.backend   # see terraform/README.md

# Review the plan
terraform plan -var-file=prod.tfvars

# Apply (creates the VM)
terraform apply -var-file=prod.tfvars
```

The VM will boot from the Talos ISO. You should see it in the Proxmox console showing the Talos maintenance screen with the IP address.

### 1.6 Configure Talos

Review these files and update them for your network:

- `terraform/talos/prod.tfvars`: node names, roles, addresses, gateway and versions
- `talos/patches/all.yaml`: DNS and time servers

For a new cluster, also make new cluster secrets, and save them in 1Password. Use a vault that the service
account of the operator can't read:

```bash
talosctl gen secrets --output-file /tmp/talsecret.yaml
op document create /tmp/talsecret.yaml --title talos-secrets --vault <vault>
rm /tmp/talsecret.yaml
```

Then put the secrets into the Terraform state, as described in "Restore the secrets" in
[talos/UPGRADE.md](../talos/UPGRADE.md).

### 1.7 Install Talos and Bootstrap the Cluster

Each VM must show the Talos maintenance screen and be reachable on the address it has in
`prod.tfvars`, for example through a DHCP reservation.

```bash
cd terraform/talos
terraform apply -var-file=prod.tfvars
```

This installs Talos on the nodes one by one, and then bootstraps etcd.

### 1.8 Set Up talosctl

Make a client config as described in "Set up your shell" in [talos/UPGRADE.md](../talos/UPGRADE.md),
then check the cluster:

```bash
talosctl --nodes <control-plane-ip> etcd status
```

### 1.9 Get Kubeconfig

```bash
# Get kubeconfig and merge into default location
talosctl --nodes 192.168.30.50 kubeconfig ~/.kube/config

# Or save to a separate file
talosctl --nodes 192.168.30.50 kubeconfig ./kubeconfig

# Verify connection
kubectl get nodes
```

Expected output:
```
NAME         STATUS     ROLES           AGE   VERSION
talos-cp01   NotReady   control-plane   1m    v1.32.0
```

The node shows `NotReady` because we haven't installed a CNI yet.

### Phase 1 Verification

```bash
# Verify Talos is healthy
talosctl --nodes 192.168.30.50 health

# Verify Kubernetes API is accessible
kubectl cluster-info

# Verify node exists (will be NotReady without CNI)
kubectl get nodes
```

## Phase 2: Core Platform Bootstrap

### 2.1 Install Cilium (CNI)

The cluster cannot schedule pods until a CNI is installed.

```bash
# Add Helm repository
helm repo add cilium https://helm.cilium.io
helm repo update

# Install Cilium with Talos-specific configuration
helm install cilium cilium/cilium \
  --namespace kube-system \
  --set ipam.mode=kubernetes \
  --set kubeProxyReplacement=true \
  --set securityContext.capabilities.ciliumAgent="{CHOWN,KILL,NET_ADMIN,NET_RAW,IPC_LOCK,SYS_ADMIN,SYS_RESOURCE,DAC_OVERRIDE,FOWNER,SETGID,SETUID}" \
  --set securityContext.capabilities.cleanCiliumState="{NET_ADMIN,SYS_ADMIN,SYS_RESOURCE}" \
  --set cgroup.autoMount.enabled=false \
  --set cgroup.hostRoot=/sys/fs/cgroup \
  --set k8sServiceHost=localhost \
  --set k8sServicePort=7445 \
  --set gatewayAPI.enabled=true \
  --set l2announcements.enabled=true \
  --set externalIPs.enabled=true \
  --set hubble.enabled=true \
  --set hubble.relay.enabled=true \
  --set operator.replicas=1

# Wait for Cilium to be ready
kubectl -n kube-system wait --for=condition=ready pod -l app.kubernetes.io/name=cilium-agent --timeout=300s
```

Verify Cilium installation:

```bash
# Check Cilium status
kubectl -n kube-system get pods -l app.kubernetes.io/part-of=cilium

# Verify node is now Ready
kubectl get nodes
```

Expected output:
```
NAME         STATUS   ROLES           AGE   VERSION
talos-cp01   Ready    control-plane   5m    v1.32.0
```

### 2.2 Create the ArgoCD Namespace and the 1Password Token

```bash
kubectl create namespace argocd
```

Then create the token Secret of the 1Password operator, as described in "Create the operator's token" in
[Secrets](secrets.md).

### 2.3 Install ArgoCD

```bash
# Add Helm repository
helm repo add argo https://argoproj.github.io/argo-helm
helm repo update

# Install ArgoCD
cd ../kubernetes/bootstrap/argocd
helm install argocd argo/argo-cd \
  --namespace argocd \
  --values values.yaml

# Wait for ArgoCD to be ready
kubectl -n argocd wait --for=condition=ready pod -l app.kubernetes.io/name=argocd-server --timeout=300s
```

### 2.4 Access ArgoCD UI

```bash
# Get the initial admin password
kubectl -n argocd get secret argocd-initial-admin-secret -o jsonpath="{.data.password}" | base64 -d
echo  # Add newline

# Port forward to access the UI
kubectl port-forward svc/argocd-server -n argocd 8080:443
```

Open https://localhost:8080 in your browser:
- Username: `admin`
- Password: (from the command above)

### 2.5 Configure Git Repository

Update repository URLs in the manifests:

```bash
cd ../../../

# Update the repository URL in all App-of-Apps files
# Replace YOUR_GITHUB_USERNAME with your actual username
sed -i '' 's|https://github.com/YOUR_GITHUB_USERNAME/homelab.git|https://github.com/YOUR_ACTUAL_USERNAME/homelab.git|g' \
  kubernetes/core/argocd-apps.yaml \
  kubernetes/apps/apps.yaml \
  kubernetes/observability/observability.yaml
```

### 2.6 Update Configuration Files

Update the configuration with your values:

```bash
# Update TrueNAS IP and pool name
sed -i '' 's/TRUENAS_IP/192.168.30.XX/g' kubernetes/core/nfs-csi/storageclass.yaml
sed -i '' 's/POOL_NAME/your-pool-name/g' kubernetes/core/nfs-csi/storageclass.yaml

# Update email in cert-manager
sed -i '' 's/YOUR_EMAIL@example.com/your@email.com/g' kubernetes/core/cert-manager/clusterissuer.yaml
```

### 2.7 Create the Secrets

Create the items listed in [Secrets](secrets.md) in 1Password, and put their IDs in the `OnePasswordItem`
files. Make random values with `openssl rand -base64 32`.

### 2.8 Create Cloudflare Tunnel

```bash
# Login to Cloudflare
cloudflared tunnel login

# Create tunnel
cloudflared tunnel create homelab

# Note the tunnel ID from the output
# Credentials are saved to ~/.cloudflared/<tunnel-id>.json

# View credentials
cat ~/.cloudflared/<tunnel-id>.json
```

Put that JSON in the `credentials.json` field of the 1Password item `cloudflared-credentials`.

Create DNS records in Cloudflare:
- `plex.lorenzodebie.be` -> CNAME to `<tunnel-id>.cfargotunnel.com` (Proxied)
- `requests.lorenzodebie.be` -> CNAME to `<tunnel-id>.cfargotunnel.com` (Proxied)

### 2.9 Commit and Push

```bash
git add -A
git commit -m "Configure homelab"
git push origin main
```

### 2.10 Apply Root Applications

```bash
# Apply the App-of-Apps manifests
kubectl apply -f kubernetes/core/argocd-apps.yaml
kubectl apply -f kubernetes/apps/apps.yaml
kubectl apply -f kubernetes/observability/observability.yaml
```

ArgoCD will now automatically sync all applications.

### Phase 2 Verification

```bash
# Check ArgoCD applications
kubectl get applications -n argocd

# Watch sync progress
watch kubectl get applications -n argocd

# Check all pods across namespaces
kubectl get pods -A
```

## Phase 3: Application Deployment

Phase 3 is mostly automatic - ArgoCD deploys everything. However, some applications need initial configuration.

### 3.1 Wait for Core Components

Monitor ArgoCD until core components are healthy:

```bash
# Required before applications work:
# - cilium (CNI)
# - cert-manager (TLS)
# - nfs-csi (storage)
# - gateway-api (ingress)

kubectl get applications -n argocd | grep -E "cilium|cert-manager|nfs-csi|gateway-api"
```

All should show `Synced` and `Healthy`.

### 3.2 Configure Pi-hole DNS

Add DNS records to Pi-hole for internal access:

1. Access Pi-hole admin (http://192.168.30.45/admin)
2. Go to Local DNS > DNS Records
3. Add wildcard record:
   - Domain: `int.lorenzodebie.be` (Pi-hole may not support wildcards - add individual records)
   - IP: `192.168.30.61`

Or add individual records:
```
sonarr.int.lorenzodebie.be     -> 192.168.30.61
radarr.int.lorenzodebie.be     -> 192.168.30.61
prowlarr.int.lorenzodebie.be   -> 192.168.30.61
qbittorrent.int.lorenzodebie.be -> 192.168.30.61
grafana.int.lorenzodebie.be    -> 192.168.30.61
argocd.int.lorenzodebie.be     -> 192.168.30.61
auth.int.lorenzodebie.be       -> 192.168.30.61
```

### 3.3 Verify Applications

```bash
# Check all pods are running
kubectl get pods -n media
kubectl get pods -n observability

# Check PVCs are bound
kubectl get pvc -A

# Check services have LoadBalancer IPs
kubectl get svc -A | grep LoadBalancer
```

### Phase 3 Verification

```bash
# Test internal access (requires DNS configured)
curl -k https://sonarr.int.lorenzodebie.be

# Test public access
curl https://plex.lorenzodebie.be/web

# Check certificate status
kubectl get certificates -A
```

## Post-Installation

### Access Services

**Public (via Cloudflare Tunnel)**:
- Plex: https://plex.lorenzodebie.be
- Overseerr: https://requests.lorenzodebie.be

**Internal (via Gateway + Tailscale/LAN)**:
- ArgoCD: https://argocd.int.lorenzodebie.be
- Grafana: https://grafana.int.lorenzodebie.be
- Sonarr: https://sonarr.int.lorenzodebie.be
- Radarr: https://radarr.int.lorenzodebie.be
- Prowlarr: https://prowlarr.int.lorenzodebie.be
- qBittorrent: https://qbittorrent.int.lorenzodebie.be
- Authentik: https://auth.int.lorenzodebie.be

### Initial Application Setup

See [Applications Documentation](applications.md) for:
- Plex initial setup and library configuration
- Sonarr/Radarr root folder configuration
- Prowlarr indexer setup
- qBittorrent settings
- Authentik SSO integration

### Save Important Files

Securely back up these files:

1. **Your 1Password sign-in**: all secrets are in there. Make sure you can sign in without the homelab
2. **`talos-secrets` in 1Password**: Backup of the Talos cluster secrets
3. **The Terraform access keys**: for the state and for Proxmox, see `terraform/README.md`

### Cleanup

```bash
# Delete initial ArgoCD admin secret (after changing password)
kubectl delete secret argocd-initial-admin-secret -n argocd

# Remove the Talos ISO from VM (optional - keeps boot faster)
# Done via Proxmox UI: VM > Hardware > CD/DVD Drive > Remove
```

## Next Steps

- [Architecture](architecture.md) - Understand how everything fits together
- [Secrets Management](secrets.md) - Learn how to manage secrets
- [Maintenance](maintenance.md) - Ongoing operations and upgrades
- [Troubleshooting](troubleshooting.md) - Common issues and solutions
