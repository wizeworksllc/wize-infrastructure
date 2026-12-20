# NounIQ on Sparx AKS

This root owns the NounIQ subnet, PostgreSQL server and database, vault and
secrets, registry and role assignments in a separate Azure state. The shared
Azure root owns the VNet, private DNS zone, AKS and ingress IP. Reserve
10.20.16.112/28 for this delegation. The shared release workflow does not
apply this root. Never import its resources into the shared state concurrently.

Use the existing Sparx Azure subscription and a Terraform operator with state
access. Set ARM_SUBSCRIPTION_ID to the subscription, TF_VAR_kubelet_object_id
to identityProfile.kubeletidentity.objectId from the target AKS cluster, and
TF_VAR_operator_object_id to the designated vault operator object ID. A different
operator ID transfers the role grant. Inspect any such change before applying.

Run terraform init, terraform validate and terraform plan here. Keep saved
plans and state private. A database restore must target a new server and be
checked in isolation before cutover. Restore credentials and role separation
must agree with the application deployment.

The NounIQ release deploys its own namespace, runtime and migration job. It runs
from GitHub Actions in wizeworksllc/nouniq, with the identity in
terraform/bootstrap-azure/nouniq.tf. That file looks up the vault and the
registry of this root by name, so do not rename them here alone. Caddy
uses explicit managed certificates for nouniq.com and www.nouniq.com. Both
names must point at the Sparx IP. No wildcard tenant names are claimed.
Check reachability from Caddy to nouniq.nouniq.svc.cluster.local on port 80
and validate both HTTPS hosts after DNS propagation. An ingress rollback must
preserve unrelated routes added since this change.
