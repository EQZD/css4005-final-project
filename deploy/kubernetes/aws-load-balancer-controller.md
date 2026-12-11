# Optional ALB TargetGroupBinding integration

This repository intentionally does not ship a partial AWS Load Balancer
Controller IAM policy. Before applying `alb-targetgroupbinding.yaml`, install
the controller version compatible with the cluster using the official AWS
Load Balancer Controller documentation and its complete versioned IAM policy.

For this k3s cluster, use one of the documented non-EKS identity patterns:

1. attach the complete official controller policy to a dedicated controller
   node role and schedule the controller only on that node, or
2. configure an AWS-supported pod identity mechanism for the cluster.

Do not reuse the minimal k3s bootstrap role as a controller role. Install the
controller CRDs and deployment, then verify:

```sh
kubectl get crd targetgroupbindings.elbv2.k8s.aws
kubectl -n kube-system get deployment aws-load-balancer-controller
kubectl -n kube-system logs deployment/aws-load-balancer-controller
```

Only then replace the target group ARN and apply
`alb-targetgroupbinding.yaml`. Confirm actual registration with
`aws elbv2 describe-target-health`; a Terraform target group without healthy
targets is not a working ALB integration.
