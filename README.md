# CI/CD Pipeline on Azure with Terraform and Kubernetes

End-to-end CI/CD pipeline that builds a static web page into a container image, stores it in Azure Container Registry and deploys it to Azure Kubernetes Service on every push to `main`. The infrastructure is defined with Terraform, GitHub Actions authenticates to Azure with OpenID Connect (no stored secrets), and the cluster is monitored with Prometheus and Grafana.

The project was developed as a 5 ECTS special course at the Technical University of Denmark (DTU), autumn 2026.

## Contents

- [Architecture](#architecture)
- [Repository structure](#repository-structure)
- [Environment constraints](#environment-constraints)
- [Prerequisites](#prerequisites)
- [Setup from scratch](#setup-from-scratch)
- [How the pipeline works](#how-the-pipeline-works)
- [Security model](#security-model)
- [Monitoring](#monitoring)
- [Day-to-day operations](#day-to-day-operations)
- [Known limitations](#known-limitations)
- [Status](#status)

## Architecture

```mermaid
flowchart LR
    dev["Developer laptop<br/>git, terraform, az, kubectl, helm"]
    repo["GitHub repository<br/>branch main"]
    runner["GitHub Actions runner<br/>workflow build-and-deploy"]
    entra["Microsoft Entra ID<br/>OIDC token exchange"]

    subgraph azure["Azure subscription (polandcentral)"]
        subgraph rgstate["rg-tfstate (manual)"]
            sa["Storage account<br/>Terraform state"]
        end
        subgraph rgdemo["rg-cicd-demo (Terraform)"]
            acr["Container registry<br/>acrnachocicd40918"]
            aks["AKS control plane<br/>aks-cicd"]
            id["Managed identity<br/>id-github-actions"]
        end
        subgraph node["AKS node (Standard_B2s_v2)"]
            web["Deployment web<br/>2 replicas"]
            mon["Prometheus + Grafana<br/>namespace monitoring"]
        end
        lb["Load Balancer<br/>public IP"]
    end

    user["Internet user"]

    dev -- "git push" --> repo
    repo -- "push event" --> runner
    runner -- "OIDC token" --> entra
    entra -. "federated credential" .-> id
    runner -- "docker push" --> acr
    runner -- "kubectl apply" --> aks
    aks --> web
    acr -- "image pull (AcrPull)" --> web
    user --> lb --> web
    dev -. "terraform apply" .-> rgdemo
    dev -. "state" .-> sa
    dev -. "helm, port-forward" .-> mon
```

Terraform is run from the developer machine and is deliberately kept outside the pipeline. The pipeline only builds, pushes and deploys the application.

## Repository structure

```
.
├── .github/workflows/
│   └── build-push.yml       Workflow build-and-deploy (CI and CD)
├── app/
│   ├── Dockerfile           nginx:alpine serving index.html
│   └── index.html
├── docs/
│   └── monitoring-notes.md  Installation log of the monitoring stack
├── infra/                   Terraform
│   ├── providers.tf         Provider version and remote backend
│   ├── variables.tf
│   ├── main.tf              Resource group and container registry
│   ├── aks.tf               AKS cluster and AcrPull role for the kubelet
│   ├── identity.tf          Managed identity, federated credential, CI roles
│   └── outputs.tf
├── k8s/
│   └── web.yaml             Deployment (2 replicas) and LoadBalancer Service
└── monitoring/
    ├── values.yaml          Values for kube-prometheus-stack
    └── README.md            Installation and access instructions
```

## Environment constraints

The project runs on an Azure for Students subscription inside the DTU tenant. Several restrictions of that tenant shaped the design:

| Constraint | Consequence |
|---|---|
| App registrations and service principals cannot be created | CI authentication uses a user-assigned managed identity with a federated credential |
| Only five regions are allowed | All resources are in `polandcentral` |
| Regional quota of 6 vCPUs; Dv5 families have quota 0 | One node of size `Standard_B2s_v2` (fallback: `Standard_B2as_v2`) |
| Availability zones 2 and 3 are blocked | The node pool is pinned to zone 1 |
| Terraform cannot register resource providers | `resource_provider_registrations = "none"`; providers registered manually |
| CLI sessions expire after 14 days (conditional access) | Periodic `az login` for the developer; the pipeline is not affected |
| Limited credit (100 USD per year) | Free AKS tier, Basic ACR, cluster stopped when not in use |

## Prerequisites

- Azure CLI, logged in with `az login` to a subscription where you are Owner
- Terraform 1.x with the `azurerm` provider 4.x
- kubectl
- Helm 3 or later (tested with v4.3.0)
- Docker (only needed for local builds)
- GitHub CLI (`gh`), authenticated with the `repo` and `workflow` scopes

The commands below use PowerShell, as in the original environment.

## Setup from scratch

### 1. Register the resource providers

```powershell
foreach ($ns in "Microsoft.Compute","Microsoft.ContainerService","Microsoft.ContainerRegistry",
                "Microsoft.Network","Microsoft.Storage","Microsoft.ManagedIdentity") {
  az provider register --namespace $ns
}
```

### 2. Create the Terraform state storage (once, manually)

The state lives in its own resource group so that `terraform destroy` can never delete it. Access uses Entra ID instead of storage account keys.

```powershell
az group create -n rg-tfstate -l polandcentral
az storage account create -n sttfstate40918 -g rg-tfstate -l polandcentral `
  --sku Standard_LRS --min-tls-version TLS1_2 --allow-blob-public-access false

$me = az ad signed-in-user show --query id -o tsv
$sa = az storage account show -n sttfstate40918 -g rg-tfstate --query id -o tsv
az role assignment create --assignee $me --role "Storage Blob Data Contributor" --scope $sa

az storage container create -n tfstate --account-name sttfstate40918 --auth-mode login
```

Storage account names are global. If you reproduce the project, change the name here and in `infra/providers.tf`.

### 3. Create the infrastructure

```powershell
cd infra
$env:ARM_SUBSCRIPTION_ID = (az account show --query id -o tsv)
terraform init
terraform validate
terraform plan
terraform apply
```

This creates the resource group `rg-cicd-demo`, the container registry, the AKS cluster, the managed identity for GitHub Actions, its federated credential and three role assignments. The container registry name in `variables.tf` must also be globally unique.

The federated credential in `identity.tf` only trusts tokens from the branch `main` of this repository. GitHub includes the immutable numeric IDs of the owner and the repository in the token subject, so if the code is reused in another repository, the subject must be updated. The exact value appears in the error `AADSTS700213` of the first failed login.

### 4. Configure the GitHub repository

The pipeline reads three repository variables. They are identifiers, not secrets: access is controlled by the federated credential.

```powershell
gh variable set AZURE_CLIENT_ID       --body (terraform output -raw github_client_id)
gh variable set AZURE_TENANT_ID       --body (terraform output -raw tenant_id)
gh variable set AZURE_SUBSCRIPTION_ID --body (terraform output -raw subscription_id)
```

If the infrastructure is destroyed and recreated, the client ID of the identity changes and `AZURE_CLIENT_ID` must be set again.

### 5. First deployment

Make sure the cluster is running, then push a change to `app/` or run the workflow manually:

```powershell
az aks show -g rg-cicd-demo -n aks-cicd --query powerState.code -o tsv
gh workflow run build-push.yml
gh run watch
```

Get the public IP of the application:

```powershell
az aks get-credentials -g rg-cicd-demo -n aks-cicd --overwrite-existing
kubectl get service web
```

### 6. Install monitoring

See [`monitoring/README.md`](monitoring/README.md).

## How the pipeline works

The workflow `build-and-deploy` (`.github/workflows/build-push.yml`) runs on every push to `main` that changes `app/`, `k8s/` or the workflow itself, and can also be started manually.

| Step | What it does |
|---|---|
| Checkout | Gets the repository |
| Azure login | Exchanges a GitHub-signed OIDC token for a short-lived Azure token |
| ACR login | `az acr login` with that token |
| Build | `docker build`, tagged with the commit SHA |
| Push | `docker push` to the registry |
| AKS credentials | `az aks get-credentials` |
| Deploy | Replaces the image tag in the runner's copy of `k8s/web.yaml`, runs `kubectl apply` and waits for `kubectl rollout status` (120 s) |

Design choices:

- **Image tag = commit SHA.** Each image can be traced to the exact commit that produced it, and tags are never overwritten.
- **The tag is patched only in the runner.** The manifest in the repository keeps the tag `v1`, so the pipeline never needs to commit.
- **Rolling update.** Kubernetes replaces the two replicas one at a time. If the new pods do not become ready, the job fails and the previous version keeps serving traffic.

Rollback to the previous version:

```powershell
kubectl rollout history deployment/web
kubectl rollout undo deployment/web
```

## Security model

No long-lived credential is stored in GitHub. Each run requests an OIDC token from GitHub, and Microsoft Entra ID exchanges it for an Azure token after checking the issuer, the audience and the subject against the federated credential.

| Principal | Role | Scope | Purpose |
|---|---|---|---|
| `id-github-actions` | AcrPush | Container registry | Push images |
| `id-github-actions` | Azure Kubernetes Service Cluster User Role | AKS cluster | Get the kubeconfig and deploy |
| AKS kubelet identity | AcrPull | Container registry | Pull private images on the nodes |
| Developer | Storage Blob Data Contributor | State storage account | Read and write the Terraform state without keys |

Other measures:

- The registry has the admin user disabled; only Entra ID roles give access.
- The pipeline identity cannot read or modify Azure resources. With AcrPush only, `az acr show` returns "not found", which is expected.
- Grafana and Prometheus are not exposed to the Internet; access is through `kubectl port-forward`.
- The Grafana admin password is generated by the Helm chart and stored in a Kubernetes Secret, not in the repository.

## Monitoring

Prometheus and Grafana run inside the cluster, installed with the Helm chart `kube-prometheus-stack` (release `kps`, namespace `monitoring`, chart version pinned in the install command). The configuration in `monitoring/values.yaml` is sized for a single small node:

- Alertmanager disabled.
- Prometheus retention of 24 hours, without a persistent volume.
- Low requests and limits on every component; Grafana limited to 512 Mi of memory.
- Scrapes of etcd, the controller manager and the scheduler disabled, because AKS does not expose them.
- kube-proxy Service selector overridden to `component: kube-proxy`, the label used by AKS.

Access Grafana:

```powershell
kubectl -n monitoring port-forward svc/kps-grafana 3000:80
```

Open `http://localhost:3000` and log in as `admin`. The password is in the Secret `kps-grafana`:

```powershell
$p = kubectl -n monitoring get secret kps-grafana -o jsonpath="{.data.admin-password}"
[Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($p))
```

Details, measurements and problems found during the installation are in [`docs/monitoring-notes.md`](docs/monitoring-notes.md).

## Day-to-day operations

```powershell
# Start and stop the cluster. Stop it whenever it is not in use.
az aks start --name aks-cicd --resource-group rg-cicd-demo
az aks stop  --name aks-cicd --resource-group rg-cicd-demo
az aks show -g rg-cicd-demo -n aks-cicd --query powerState.code -o tsv

# Images in the registry
az acr repository show-tags --name acrnachocicd40918 --repository web -o table

# Application
kubectl get pods
kubectl get service web

# Pipeline runs
gh run list -L 5
```

The public IP of the application may change after the cluster is stopped and started again.

## Known limitations

- The deployment step fails if the cluster is stopped. Start it before pushing changes to the application.
- Terraform and the monitoring stack are applied manually from the developer machine, not by the pipeline. After a `terraform destroy` and `apply`, the Helm installation and the GitHub variables must be redone.
- Prometheus has no persistent storage: metrics are lost when the cluster is stopped.
- No alert notifications (Alertmanager disabled).
- The image tag is replaced with `sed` on the literal string `web:v1`. A placeholder or Kustomize would be more robust.
- `azure/login@v2` targets Node.js 20, which GitHub has deprecated. It currently works but should be updated when a new major version is available.

## Status

| Block | Status |
|---|---|
| Infrastructure with Terraform and remote state | Done |
| OIDC authentication from GitHub Actions | Done |
| Automated build and push | Done |
| Automated deployment to AKS | Done |
| Monitoring with Prometheus and Grafana | Done |
| Image vulnerability scan (Trivy) | Planned |
| Full `destroy` and `apply` test | Planned |
| Terraform in a separate workflow | Optional |
