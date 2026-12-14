# Monitorización: Prometheus + Grafana

Chart `kube-prometheus-stack` (repo `prometheus-community`) instalado como release `kps` en el namespace `monitoring`. Configuración en [`values.yaml`](values.yaml).

## Versiones

| Componente | Versión |
|---|---|
| Chart kube-prometheus-stack | 96.2.1 |
| Prometheus Operator | v0.95.2 |
| Prometheus | v3.17.0 |
| Grafana | 13.4.0 |
| kube-state-metrics | v2.21.0 |
| node-exporter | v1.13.1 |
| Kubernetes (AKS) | 1.36 |
| Helm (cliente) | v4.3.0 |

## Instalar / actualizar

El mismo comando sirve para las dos cosas. La versión del chart va siempre fijada.

```bash
helm repo add prometheus-community https://prometheus-community.github.io/helm-charts
helm repo update
helm upgrade --install kps prometheus-community/kube-prometheus-stack \
  -n monitoring --create-namespace \
  -f monitoring/values.yaml --version 96.2.1
```

Para cambiar a una versión nueva del chart: revisar las notas de upgrade del chart (pueden requerir actualizar CRDs a mano), cambiar `--version` y actualizar este README.

## Desinstalar

```bash
helm uninstall kps -n monitoring
kubectl delete namespace monitoring
```

`helm uninstall` no borra las CRDs del operador (`*.monitoring.coreos.com`). Si se quiere dejar el clúster limpio del todo:

```bash
kubectl get crd -o name | grep monitoring.coreos.com | xargs kubectl delete
```

## Contraseña de Grafana

Usuario `admin`. La contraseña la genera el chart y vive en el Secret `kps-grafana` (no está en el repo):

```bash
kubectl -n monitoring get secret kps-grafana -o jsonpath="{.data.admin-password}" | base64 -d; echo
```

En PowerShell:

```powershell
$b = kubectl -n monitoring get secret kps-grafana -o jsonpath="{.data.admin-password}"
[Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($b))
```

Se mantiene entre `helm upgrade`; solo cambia si se desinstala y se vuelve a instalar.

## Acceso (solo port-forward)

Ni Grafana ni Prometheus están expuestos fuera del clúster (Services `ClusterIP`, sin Ingress).

```bash
# Grafana -> http://localhost:3000
kubectl -n monitoring port-forward svc/kps-grafana 3000:80

# Prometheus -> http://localhost:9090 (targets en /targets)
kubectl -n monitoring port-forward svc/kps-kube-prometheus-stack-prometheus 9090:9090
```

Dashboards útiles: *Kubernetes / Compute Resources / Node (Pods)*, *… / Namespace (Pods)*, *… / Pod*, *Node Exporter / Nodes*.

## Limitaciones

- Prometheus sin volumen persistente y con retención de 24h: los datos se pierden si el pod se reinicia o se para el clúster.
- Grafana tampoco persiste: cambios hechos a mano en la UI (dashboards nuevos, usuarios) se pierden al reiniciar el pod. Los dashboards del chart se vuelven a provisionar solos.
- Alertmanager desactivado: las reglas de alerta se evalúan en Prometheus pero no se notifica nada.
