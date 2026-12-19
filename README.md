# Project Bedrock

InnovateMart's Online Boutique on Amazon EKS — infrastructure as code, images
built and pushed by a pipeline, traffic through an ALB, carts in ElastiCache,
and dashboards in Grafana.

Everything is in `us-east-1` and tagged `Project = barakat-2026-capstone`.

| | |
|---|---|
| Reference app | [microservices-demo](https://github.com/GoogleCloudPlatform/microservices-demo) at tag `v0.10.7` |
| Cluster | `project-bedrock-cluster`, EKS 1.37, 3 × `t3.medium` |
| Store | see `store_url` in [`submission.json`](submission.json) |
| Running cost | about $0.34/hour, roughly $8 a day |

## Architecture

![Architecture](architecture.png)

Traffic arrives at an internet-facing ALB in the two public subnets. The ALB was
not created by hand — the AWS Load Balancer Controller builds it from
[`k8s/ingress.yaml`](k8s/ingress.yaml) and finds the subnets to put it in by
reading the `kubernetes.io/role/elb` tags that `terraform/vpc.tf` sets. Targets
are pod IPs (`target-type: ip`), so the ALB talks to the frontend pods directly
rather than through a node port.

The eleven services run on a managed node group in the two private subnets.
Their only route out is the single NAT gateway, which is what lets them pull
images from ECR and reach ElastiCache and Secrets Manager.

Three things are worth pointing out because they are decisions rather than
defaults:

**The cart's data lives outside the cluster.** The chart would normally create a
`redis-cart` pod, which loses every cart when it restarts.
[`helm/values-eks.yaml`](helm/values-eks.yaml) turns that off, and the cart
service is pointed at an ElastiCache cluster in the private subnets instead.
Terraform writes the endpoint into Secrets Manager; the deploy step reads it back
and passes it to Helm. The endpoint is therefore never typed by hand and never
committed.

**The controller gets its AWS permissions through EKS Pod Identity, not IRSA.**
There is no OIDC provider for the cluster and no `eks.amazonaws.com/role-arn`
annotation on the service account. The binding lives in
`aws_eks_pod_identity_association` in `terraform/eks.tf`, which maps the
`aws-load-balancer-controller` service account in `kube-system` to the
`bedrock-lbc` role.

**Cluster authorisation is API-only.** `authentication_mode = "API"` means the
`aws-auth` ConfigMap is not used at all. Who can do what in the cluster is
declared as `aws_eks_access_entry` resources, so it shows up in a plan like any
other change.

## Prerequisites

| Tool | Version |
|---|---|
| Terraform | 1.11 or later — `use_lockfile` in the S3 backend needs it |
| AWS CLI | v2 |
| kubectl | matching 1.37 |
| Helm | 3 |
| Docker | with buildx, 4 CPUs / 8 GB / 20 GB free |
| jq, git | any recent version |

You also need an AWS account you control, with MFA on the root user and an IAM
identity to work as. Never work as root.

Before the first apply:

```bash
# 1. The state bucket. Terraform cannot create the bucket that holds its own
#    state, so this is the one resource made outside Terraform.
./scripts/bootstrap-state-bucket.sh <student-id>

# 2. Put that bucket name into terraform/backend.tf, replacing <student-id>.

# 3. Your own values.
cp terraform/terraform.tfvars.example terraform/terraform.tfvars
$EDITOR terraform/terraform.tfvars

# 4. The reference app. src/ and helm-chart/ are copied in at v0.10.7 and
#    helm-chart/ is never edited.
git clone --depth 1 --branch v0.10.7 \
  https://github.com/GoogleCloudPlatform/microservices-demo.git /tmp/md
cp -r /tmp/md/src /tmp/md/helm-chart .
rm -rf /tmp/md
```

`cluster_admin_principal_arns` in `terraform.tfvars` must contain the identity
you run `terraform apply` as. If it is empty you will create a cluster you cannot
run `kubectl` against.

## Rehearsal on the AWS Emulator

The emulator accepts the same API calls as AWS, runs on your machine, costs
nothing and needs no account. It will not run pods or store images, but it will
tell you whether the Terraform is valid and idempotent — which is most of what
goes wrong.

```bash
# Linux: install the package and run `aws-emulator --telemetry off`.
# macOS and Windows: there is no native package, so use the container.
docker build -t aws-emulator emulator/
docker run --rm -d --name aws-emulator --memory=2g -p 127.0.0.1:9297:9297 \
  -e HOME="$HOME" -v "$HOME/.aws/emulator:$HOME/.aws/emulator" \
  aws-emulator -p 9297 --telemetry off

./scripts/rehearse-on-emulator.sh
```

The script unsets your real credentials before anything else, points the shell at
the emulator, refuses to continue unless `sts get-caller-identity` returns account
`000000000000`, writes a local-backend override so the rehearsal cannot touch the
S3 state, then applies and re-plans — saving both logs under `evidence/`.

It is done when `evidence/emulator-apply.txt` ends with `Apply complete!` and
`evidence/emulator-replan.txt` says `No changes.` A re-plan that is not clean
means the configuration is not idempotent, and the same drift will appear against
real AWS.

How the switch works: `variables.tf` declares `use_emulator`, `emulator.tfvars`
sets it to `true`, and `providers.tf` uses it to turn on a `dynamic "endpoints"`
block plus the CA bundle, credentials file and the three `skip_*` checks. When it
is `false` every one of those evaluates to `null`, which Terraform treats as
unset, so the provider behaves normally.

Only the seven services this project calls are redirected. Anything outside that
list would reach real AWS during a rehearsal — which is why there is no
CloudWatch log group resource in `eks.tf`, and why the AWS Budget is excluded
with `count = var.use_emulator ? 0 : 1`.

Emulator state is lost when the container stops. The script deletes
`emulator.tfstate` on every run, so just run it again.

## Deploy

```bash
# 1. Infrastructure. About 11 minutes: 8-9 of it the EKS control plane, 5 the
#    cache, overlapping.
terraform -chdir=terraform init
terraform -chdir=terraform apply

aws eks update-kubeconfig --name project-bedrock-cluster --region us-east-1
kubectl get nodes                      # 3 nodes, Ready
terraform -chdir=terraform plan        # No changes.

# 2. The Load Balancer Controller. Pinned to chart 3.7.1, which is the release
#    the vendored IAM policy came from.
./scripts/install-lbc.sh

# 3. Images. The pipeline does this on every push; this is the first-run path.
PREFIX=$(terraform -chdir=terraform output -raw ecr_repository_prefix)
TAG=$(git rev-parse HEAD)
aws ecr get-login-password | docker login --username AWS --password-stdin "${PREFIX%%/*}"

for s in adservice checkoutservice currencyservice emailservice frontend \
         loadgenerator paymentservice productcatalogservice \
         recommendationservice shippingservice; do
  docker buildx build --platform linux/amd64 -t "$PREFIX/$s:$TAG" --push "src/$s"
done
# cartservice builds from one level deeper
docker buildx build --platform linux/amd64 \
  -t "$PREFIX/cartservice:$TAG" --push src/cartservice/src

# 4. The shop.
./scripts/deploy-app.sh

# 5. Monitoring.
helm upgrade --install kps \
  oci://ghcr.io/prometheus-community/charts/kube-prometheus-stack \
  -n monitoring --create-namespace \
  -f monitoring/kps-values.yaml --wait --timeout 10m

kubectl port-forward -n monitoring svc/kps-grafana 3000:80
# then open the "Kubernetes / Compute Resources / Namespace (Pods)" dashboard
# for namespace online-boutique and save evidence/grafana-boutique.png

# 6. Record the outputs the grader reads.
terraform -chdir=terraform output -json > grading.json
```

Always build with `--platform linux/amd64`. The upstream Dockerfiles default
their platform arguments to amd64, so a plain `docker build` on an Apple Silicon
machine produces an image *labelled* arm64 that contains amd64 binaries. It
pushes without complaint and then fails to start on the nodes.

Check it before telling anyone it works:

```bash
./scripts/self-check.sh         # the Section 9 checks, as yourself
./scripts/check-dev-access.sh   # the DEV-* checks, as bedrock-dev-view
```

## Pipeline

Two workflows, both authenticating with GitHub OIDC. There are no AWS keys in
the workflows and none stored as repository secrets — the only secret is
`AWS_ROLE_ARN`, which holds the ARN of `bedrock-github-actions` and is not a
credential.

| Workflow | Runs on | Does |
|---|---|---|
| [`terraform.yml`](.github/workflows/terraform.yml) | PRs and pushes to `main` under `terraform/**` | PR: `fmt -check`, `validate`, `plan`, and posts the plan as a comment headed `### Terraform plan`. Push to `main`: `apply -auto-approve` in the `production` environment |
| [`deploy.yml`](.github/workflows/deploy.yml) | pushes to `main` under `src/**`, `helm/**`, `k8s/**`, and `workflow_dispatch` | Builds all 11 images in parallel for `linux/amd64`, tags them with the commit SHA, pushes to ECR, deploys the chart, applies the Ingress, and fails the run unless `/_healthz` returns 200 |

The `production` environment needs you added as a required reviewer in the
repository settings. Without that, merging to `main` applies to AWS with nobody
looking.

The OIDC trust policy allows `repo:<owner>/<repo>:*`. The wildcard is needed
because the two workflows present different subjects — a pull request job is
`...:pull_request` while an environment job is `...:environment:production` — so
pinning to either one breaks the other.

Every deploy rebuilds and repushes all eleven images under the same tag. The
chart uses a single `images.tag` for every service, so a partial build would
leave some services pointing at an image that does not exist.

## Teardown

In this order. Steps 1 to 3 at the end of every work session; step 4 only after
your grade is published.

```bash
# 1. The Ingress first, then wait until the ALB is gone from the EC2 console.
kubectl delete -f k8s/ingress.yaml

# 2. The Helm releases.
helm uninstall kps -n monitoring
helm uninstall onlineboutique -n online-boutique
helm uninstall aws-load-balancer-controller -n kube-system

# 3. Everything Terraform owns. About 14 minutes.
terraform -chdir=terraform destroy

# 4. ONLY after your grade is published:
#    delete the developer's access key, then empty and delete the state bucket.
aws iam delete-access-key --user-name bedrock-dev-view --access-key-id <AKID>
aws s3 rm s3://bedrock-tfstate-<student-id> --recursive
aws s3api delete-bucket --bucket bedrock-tfstate-<student-id>
```

Step 1 comes first for a reason. The Load Balancer Controller creates the ALB and
its security groups *outside* Terraform's knowledge, so Terraform does not know
they exist, cannot delete them, and then cannot delete the VPC they sit in — the
destroy hangs on the VPC with no obvious cause. Deleting the Ingress makes the
controller clean up its own work before Terraform needs the VPC gone.

`./scripts/teardown.sh` runs steps 1 to 3 in order and then checks that nothing
is still billing. Two things survive on purpose: the state bucket, and the
CloudWatch log group `/aws/eks/project-bedrock-cluster/cluster`, which EKS
creates itself and Terraform does not manage. The log group holds a few KB and
costs effectively nothing.

Bring the stack back up for the grading window with `terraform apply`, a run of
`deploy.yml`, and `./scripts/install-lbc.sh` — then update `store_url` in
`submission.json`, because the ALB gets a new address every time.

## Bonus

### BON-03 Self-healing

Two failures were injected into the running stack on 19 December 2026 while a
one-second HTTP probe ran against the ALB. Raw output is in
`evidence/bon03-before.txt`, `evidence/bon03-probe.txt` and
`evidence/bon03-after.txt`. All times are WAT.

#### Test 1 — delete the frontend pod

| | |
|---|---|
| Pod deleted | `frontend-58b7dbfbcc-2l4ds` at 17:56:14 |
| Last HTTP 200 | 17:56:18 |
| Errors observed | 17:56:20 `502`, 17:56:22 `000`, 17:56:27–17:56:34 `503` |
| First HTTP 200 | 17:56:36 |
| **Shop unavailable** | **18 seconds** |

The Deployment scheduled the replacement, `frontend-58b7dbfbcc-62vmt`, within
8 seconds on the same node. The remaining time is the readiness probe passing
and the Load Balancer Controller registering the new pod IP as a healthy target
on the ALB. Because `target-type: ip`, the ALB talks to pod IPs directly, so a
replacement pod is only reachable once its IP is registered and health-checked.

#### Test 2 — terminate a node

`ip-10-0-133-54.ec2.internal` (`i-024c912657a3e86b6`, `t3.medium`, `us-east-1a`)
was chosen because it hosted five of the eleven services: `frontend`,
`checkoutservice`, `currencyservice`, `productcatalogservice` and
`shippingservice`.

| | |
|---|---|
| Instance terminated | 17:59:32 |
| Last HTTP 200 | 17:59:33 |
| Errors observed | 17:59:35 `502`, 17:59:37 `000`, 17:59:42–17:59:51 `503`, 17:59:53–17:59:57 `500` |
| First HTTP 200 | 17:59:59 |
| **Shop unavailable** | **26 seconds** |
| Replacement node `Ready` | `ip-10-0-131-167.ec2.internal`, ~18:01:55 (~2m20s after termination) |
| All 11 pods `Running` again | 18:03:45 |

Two things are worth drawing out.

First, recovery took 26 seconds rather than the five minutes a reader might
expect. Every pod carries a default `node.kubernetes.io/unreachable:NoExecute`
toleration with `tolerationSeconds: 300`, so a node that merely stops responding
keeps its pods for five minutes in case the outage is a transient network
partition. That path was not taken here: the instance genuinely disappeared from
EC2, the AWS cloud controller manager saw it was gone and deleted the Node
object outright, and deleting a Node evicts its pods immediately. A terminated
instance therefore recovers an order of magnitude faster than an unreachable one.

Second, the `500`s between 17:59:53 and 17:59:57 show the shop recovering in
layers rather than all at once: the frontend was already answering, but some of
the gRPC backends it calls had not finished rescheduling.

The five evicted pods were rescheduled onto the two surviving nodes within
seconds, before the replacement node existed. The replacement node joined
empty and the node group returned to its desired count of 3 without
intervention.
