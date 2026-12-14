# Monitoring with Prometheus and Grafana

Date: 2026-12-14

## Goal

Add in-cluster monitoring (Prometheus and Grafana) to the AKS cluster `aks-cicd` in a reproducible way, without adding nodes or Azure resources. The cluster has a single `Standard_B2s_v2` node (2 vCPU, 8 GB) and the subscription quota rules out scaling, so the stack had to fit next to the existing workload.

## What was done

1. Started the cluster (it was stopped) and fetched credentials.
2. Measured node capacity before installing.
3. Wrote `monitoring/values.yaml` for the `kube-prometheus-stack` Helm chart and installed it as release `kps` in namespace `monitoring`, with the chart version pinned to 96.2.1 (latest stable at the time).
4. Checked Prometheus targets and Grafana, fixed two issues (below), and measured capacity again.

The CI/CD pipeline, the Terraform code and the `web` application were not modified.

## Configuration decisions

| Decision | Reason |
|---|---|
| Alertmanager disabled | No notification channel is needed for the course; saves one pod. |
| Prometheus retention 24h, no persistent volume | Keeps memory and disk use low and avoids creating an Azure managed disk. Data is lost on pod restart or cluster stop, which is acceptable for a demo cluster that is stopped when not in use. |
| Low requests/limits on every component | Leaves CPU requests available on the only node. Requests are set close to observed use; limits give room for spikes. |
| Grafana and Prometheus as `ClusterIP`, no Ingress | Nothing is exposed to the internet; access is through `kubectl port-forward`, which requires cluster credentials. |
| Grafana admin password not in the repository | The chart generates a random password and stores it in the Secret `kps-grafana`. It survives `helm upgrade`. |
| kubeEtcd, kubeControllerManager, kubeScheduler scrapes disabled | On AKS the control plane is managed by Azure and these components are not reachable from the cluster network, so their targets would always be down. The API server is reachable and stays monitored. |
| Chart version pinned | Makes the installation reproducible; upgrades are an explicit change. |

## Problems and solutions

**kube-proxy had no target.** With the chart defaults, the kube-proxy job did not appear in Prometheus at all (it was neither up nor down). The chart creates a Service that selects pods with `k8s-app=kube-proxy`, but AKS labels the kube-proxy DaemonSet with `component=kube-proxy`, so the Service had no endpoints. kube-proxy on AKS binds its metrics to `0.0.0.0:10249`, so the metrics were available. Instead of disabling the scrape, the Service selector was overridden to `component: kube-proxy`. The target is now up and the "Kubernetes / Proxy" dashboard has data.

**Broken Alertmanager datasource in Grafana.** With Alertmanager disabled, the chart still provisioned a Grafana datasource pointing to a non-existent Alertmanager service. It was disabled with `grafana.sidecar.datasources.alertmanager.enabled: false`. Grafana does not delete provisioned datasources that disappear from the configuration, so the running Grafana pod was restarted once; since Grafana has no persistent storage, a fresh install never creates the datasource.

**Grafana restarted on the first upgrade.** The first `helm upgrade` re-rendered the admin Secret with different YAML quoting (the chart reads the existing Secret instead of generating a new password). The password itself did not change, but the Secret checksum annotation did, so the Grafana pod was recreated once. Later upgrades did not restart it.

**Grafana OOMKilled when the UI was loaded.** Symptom: the Grafana pod restarted (2 restarts) as soon as the web UI was opened. `kubectl describe` showed `Reason: OOMKilled` with a memory limit of 256Mi, which is too low for Grafana 13 while rendering dashboards. Fix: `grafana.resources` set to limits `cpu: 500m, memory: 512Mi` and requests `cpu: 50m, memory: 256Mi`, applied with `helm upgrade` (same chart version, 96.2.1). A first attempt changed `values.yaml` but `helm get values` still showed 256Mi for a while; the fix is only considered applied once `helm get values` shows 512Mi and a new pod reports `Limits: memory 512Mi`. After the fix the new pod was tested through port-forward with an authenticated session: home page, `/api/search` and the 8 "Kubernetes / Compute Resources" dashboards (by UID, API and page), 5 rounds, all HTTP 200. Restarts stayed at 0 and `kubectl top` reported 259Mi for the `grafana` container (about 51% of the limit; the two sidecars use about 80Mi each and have no limit set).

The initial verification did not catch this problem because it only called `/api/health` and the API; it never loaded the web UI or dashboards, which is what drives Grafana's memory use. Verification now includes loading dashboards.

No pod stayed in `Pending`; no component had to be removed for lack of resources.

## Verification

- All pods in `monitoring` are `Running` (Prometheus, Prometheus Operator, Grafana, kube-state-metrics, node-exporter).
- The `web` pods are still `Running` and the application answers HTTP 200 on its public IP.
- Prometheus has 13 active targets, all `up`: apiserver, kubelet (metrics, cadvisor, probes), coredns (2), kube-proxy, node-exporter, kube-state-metrics, Prometheus Operator, Prometheus, Grafana.
- Grafana `/api/health` returns `database: ok`. 25 dashboards are provisioned, including Kubernetes node, pod, namespace and workload views. Only the Prometheus datasource is present, and a test query through Grafana returned data.
- After the OOMKilled fix: the home page, `/api/search` and 8 Compute Resources dashboards were loaded repeatedly with an authenticated session, with no restarts (see above).

## Resource usage

Single node, allocatable 1900m CPU and 5788 MiB memory.

| | Before | After | Change |
|---|---|---|---|
| CPU requests | 1027m (54%) | 1222m (64%) | +195m |
| Memory requests | 1058 MiB (18%) | 1554 MiB (26%) | +496 MiB |
| CPU use (`kubectl top node`) | 514m (27%) | 219m (11%) | see note |
| Memory use (`kubectl top node`) | 978 MiB (16%) | 1981 MiB (34%) | +1003 MiB |

Note: the "before" CPU figure was taken about two minutes after the cluster was started, while system pods were still starting, so it overstates normal idle CPU. The memory figures are more reliable: the stack adds roughly 1 GiB of real memory use. Of that, Prometheus is the largest consumer (about 190 MiB a few minutes after start; it will grow with 24h of data but is limited to 1 GiB).

After installation about 680m CPU and 4.1 GiB of memory remain unrequested on the node.

## Versions

Chart kube-prometheus-stack 96.2.1, Prometheus Operator v0.95.2, Prometheus v3.17.0, Grafana 13.4.0, kube-state-metrics v2.21.0, node-exporter v1.13.1, AKS Kubernetes 1.36, Helm v4.3.0.

## Limitations

- Metrics are lost when the Prometheus pod restarts or the cluster is stopped.
- No alert notifications (Alertmanager disabled).
- Control plane components other than the API server are not monitored, because AKS does not expose them.
