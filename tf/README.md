# Terraform

The AWS resources behind the homelab, in three root modules. Each has its own
state in the `javydekoning-iac` S3 bucket, so they are planned and applied
separately.

| Module                          | Purpose                                                |
|---------------------------------|--------------------------------------------------------|
| [homelab](homelab/)             | DNS: the `javydekoning.com` zone and its fixed records |
| [kopia](kopia/)                 | Storage for the Kopia backups                          |
| [rolesanywhere](rolesanywhere/) | AWS access for workloads in the cluster, without keys  |

Use [OpenTofu](https://opentofu.org/): the backend block in `homelab` uses
variables, which Terraform does not allow.

```bash
tofu -chdir=tf/<module> init
tofu -chdir=tf/<module> plan
tofu -chdir=tf/<module> apply
```

## homelab

The public hosted zone for `javydekoning.com`, with the mail records (MX and SPF)
and the `*.k8s` record that points at the cluster's LAN address.

The `wg`, `lab` and `*.lab` records hold the WAN IP. They are managed by
[ddns-route53](../k8s/cluster-apps/ddns-route53/), not here.

## kopia

The backup bucket `javydekoning-homelab-backup` and its policy, which refuses
plain HTTP. The bucket cannot be destroyed through Terraform. Versioning is off:
Kopia keeps its own history.

Kopia's permissions on the bucket are in `rolesanywhere`. Restoring without a
cluster is described in the [main README](../README.md#backup--restore).

## rolesanywhere

Lets pods log in to AWS with
[IAM Roles Anywhere](https://docs.aws.amazon.com/rolesanywhere/latest/userguide/introduction.html)
instead of an access key. cert-manager's in-cluster CA
([homelab-ca](../k8s/cluster-critical/cert-manager/private-ca.yaml)) signs a
client certificate for each workload, and a signing helper sidecar exchanges it
for temporary credentials.

The module holds one trust anchor, and a role and profile per workload. A role
can only be assumed with a certificate from that CA whose common name matches.

| Role                          | May                                                  |
|-------------------------------|------------------------------------------------------|
| `homelab-ra-external-secrets` | Read Secrets Manager secrets named `k8s*`            |
| `homelab-ra-cert-manager`     | Write `_acme-challenge` TXT records (DNS-01)         |
| `homelab-ra-ddns-route53`     | Update the `wg`, `lab` and `*.lab` A records         |
| `homelab-ra-karakeep`         | Read, write and delete in the Karakeep asset bucket  |
| `homelab-ra-kopia`            | Read, write and delete under `kopia/` in the backups |

It relies on the zone from `homelab` and the bucket from `kopia`.

### After rebuilding the cluster

A new cluster has a new CA, so AWS refuses its certificates until you upload the
new public certificate and commit it. The ARNs stay the same.

```bash
kubectl -n cert-manager get secret homelab-ca \
  -o jsonpath='{.data.tls\.crt}' | base64 -d > tf/rolesanywhere/homelab-ca.pem
tofu -chdir=tf/rolesanywhere apply
```

### Adding a workload

Use one name for the namespace, the certificate's common name and the role
suffix.

1. Add a role, an inline policy and a profile to `rolesanywhere.tf`, and add the
   profile and role to the outputs.
2. In the app, add a `Certificate` issued by `homelab-ca` and the signing helper
   sidecar.
   [External Secrets](../k8s/cluster-critical/external-secrets/) is the simplest
   example. [Kopia](../k8s/cluster-apps/kopia/) shows what to do when an app's
   AWS library ignores the helper's metadata endpoint.
3. Create a `rolesanywhere` ConfigMap in the namespace with `TRUST_ANCHOR_ARN`,
   `PROFILE_ARN` and `ROLE_ARN`, and add the workload to the loop in
   [k3s-jail-config](../truenas/k3s-jail-config) so a rebuild creates it too. The
   ARNs stay out of git because they contain the account ID.
