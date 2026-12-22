# My Homelab

<div align="center">

_... Powered by_ 📦

![k8s k3s argo logos](https://raw.githubusercontent.com/javydekoning/homelab/main/docs/src/assets/logo.webp)

_... Running on_ k3s, Truenas

_... Managed by_ [ArgoCD (GitOps)](https://argo-cd.readthedocs.io/en/stable/), Renovate

_... And a little bit of_ ☁️ AWS, and GitHub Actions_ 🤖

![architecture](https://raw.githubusercontent.com/javydekoning/homelab/main/docs/src/assets/homelab.drawio.png)


</div>



## Status

<div align="center">

[![MegaLinter](https://img.shields.io/github/actions/workflow/status/javydekoning/homelab/.github/workflows/mega-linter.yml?branch=main&style=flat&logo=GitHub&logoColor=white&label=Linter)](https://github.com/javydekoning/homelab/actions?query=workflow%3AMegaLinter+branch%3Amain)
[![Kubernetes](https://img.shields.io/endpoint?url=https%3A%2F%2Fkromgo.lab.javydekoning.com%2Fkubernetes_version&style=for-the-badge&logo=kubernetes&logoColor=white&color=blue&style=flat&label=Kubernetes)](https://kubernetes.io)

</div>

<div align="center">

![Truenas zpool main](https://img.shields.io/endpoint?url=https%3A%2F%2Fkromgo.lab.javydekoning.com%2Fzfs_health&style=for-the-badge&logo=truenas&logoColor=white&color=blue&style=flat&label=Truenas%20zpool%20main)
![ZFS ARC Hit Ratio](https://img.shields.io/endpoint?url=https%3A%2F%2Fkromgo.lab.javydekoning.com%2Fzfs_arc_hit_ratio&style=for-the-badge&logo=truenas&logoColor=white&color=blue&style=flat&label=ZFS%20ARC%20Hit%20Ratio)
![Uptime Robot ratio (30 days)](https://img.shields.io/uptimerobot/ratio/m796359034-bf4a20fb15ecb491d5f31727?style=flat&logo=Ubiquiti&logoColor=white&label=Uptime%20(30%20days))
![Power consumption](https://img.shields.io/endpoint?url=https%3A%2F%2Fkromgo.lab.javydekoning.com%2Fcurrent_power_consumption_watts&style=for-the-badge&logo=lightning&logoColor=white&color=blue&style=flat&label=Current%20homelab%20power%20consumption)
</div>

## Setup

Today is automated via Jailmaker. Bootstrap script can be found in `truenas/k3s-jail-config`.

## Dependency - AWS access with IAM Roles Anywhere

External Secrets (secrets prefixed `k8s` in AWS Secrets Manager), cert-manager
(Route 53 DNS-01), ddns-route53, Karakeep (S3 assets) and Kopia (backups) have no
access key: they log in with
[IAM Roles Anywhere](https://docs.aws.amazon.com/rolesanywhere/latest/userguide/introduction.html).
cert-manager's in-cluster CA (`homelab-ca`) signs a client certificate for each,
and a signing helper sidecar exchanges it for temporary credentials. The trust
anchor and one role per workload are in `tf/rolesanywhere`.

Bootstrapping a new cluster takes two manual steps:

1. The bootstrap script asks for the trust anchor ARN and one profile ARN per
   workload, and stores them in `rolesanywhere` ConfigMaps. Print them with
   `tofu -chdir=tf/rolesanywhere output`.
2. A new cluster has a new CA. Once `homelab-ca` is Ready, upload its public
   certificate from a machine with AWS admin access, and commit the new file:

```sh
kubectl -n cert-manager get secret homelab-ca \
  -o jsonpath='{.data.tls\.crt}' | base64 -d > tf/rolesanywhere/homelab-ca.pem
tofu -chdir=tf/rolesanywhere apply
```

## Backup & Restore

Backups are managed by Kopia. In the cluster it has no access key, so a restore
without a cluster uses a short-lived IAM user that you create for the occasion.

### 1. Create a temporary user (on a machine with AWS admin access)

```bash
SECRET_ARN=$(aws secretsmanager describe-secret --region eu-west-1 \
  --secret-id k8s-homelab-secrets --query ARN --output text)
BUCKET_ARN=arn:aws:s3:::javydekoning-homelab-backup

# Read the Kopia password and bucket name, and read the backups. Nothing else.
POLICY=$(cat <<EOF
{"Version":"2012-10-17","Statement":[
  {"Effect":"Allow","Action":"secretsmanager:GetSecretValue","Resource":"$SECRET_ARN"},
  {"Effect":"Allow","Action":["s3:ListBucket","s3:GetBucketLocation"],"Resource":"$BUCKET_ARN"},
  {"Effect":"Allow","Action":"s3:GetObject","Resource":"$BUCKET_ARN/kopia/*"}
]}
EOF
)

aws iam create-user --user-name kopia-restore-temp
aws iam put-user-policy --user-name kopia-restore-temp \
  --policy-name restore --policy-document "$POLICY"
aws iam create-access-key --user-name kopia-restore-temp \
  --query 'AccessKey.[AccessKeyId,SecretAccessKey]' --output text
```

The policy can read `k8s-homelab-secrets`, which holds every homelab secret, so do
step 3 as soon as you are done.

### 2. Restore (on the machine that needs the data)

```bash
# Requires awscli, kopia and jq
export AWS_REGION=eu-west-1
read -rp "Access key ID: " AWS_ACCESS_KEY_ID
read -rsp "Secret access key: " AWS_SECRET_ACCESS_KEY; echo
export AWS_ACCESS_KEY_ID AWS_SECRET_ACCESS_KEY

SECRET=$(aws secretsmanager get-secret-value --secret-id k8s-homelab-secrets \
  --query SecretString --output text)
export KOPIA_PASSWORD=$(jq -r '.kopia.KOPIA_PASSWORD' <<<"$SECRET")
BUCKET=$(jq -r '.kopia.KOPIA_BUCKET' <<<"$SECRET")
unset SECRET

# Kopia takes the access key from the environment. Read-only: nothing is written to
# the repository, and the password is not saved on this machine
kopia repository connect s3 --readonly --no-persist-credentials \
  --bucket="$BUCKET" --prefix=kopia/ --endpoint=s3.eu-west-1.amazonaws.com

kopia snapshot list --all
kopia restore <snapshot-id> /path/to/restore/target

kopia repository disconnect
```

### 3. Delete the temporary user (on the admin machine)

```bash
for key in $(aws iam list-access-keys --user-name kopia-restore-temp \
    --query 'AccessKeyMetadata[].AccessKeyId' --output text); do
  aws iam delete-access-key --user-name kopia-restore-temp --access-key-id "$key"
done
aws iam delete-user-policy --user-name kopia-restore-temp --policy-name restore
aws iam delete-user --user-name kopia-restore-temp
```
