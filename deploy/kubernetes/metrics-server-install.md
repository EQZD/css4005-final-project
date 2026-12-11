# Metrics Server prerequisite

k3s may package metrics-server, but this repository does not assume it is
healthy. Before applying the HPA, verify:

```sh
kubectl get deployment metrics-server -n kube-system
kubectl get --raw /apis/metrics.k8s.io/v1beta1/nodes
kubectl top nodes
```

If the deployment or API is absent, install the upstream release from the
official metrics-server project for the Kubernetes version in use, then repeat
the commands above. Do not apply the HPA until `kubectl top` returns metrics.
