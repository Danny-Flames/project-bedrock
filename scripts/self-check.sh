#!/usr/bin/env bash
# Runs the Section 9 checks against your own deployment, before the grader does.
#
#   ./scripts/self-check.sh
#
# Run it with YOUR admin credentials (some checks need to read things the
# developer user cannot). The developer-access checks in DEV-* are run against
# the "dev" profile separately - see scripts/check-dev-access.sh.
#
# Checks that need a human eye (APP-05 end-to-end shopping, MON-03 screenshot,
# DOC-03 diagram contents) are listed at the end as reminders, not run.
set -uo pipefail

cd "$(dirname "$0")/.."

PASS=0; FAIL=0; SKIP=0
ok()   { printf '\033[0;32m  PASS\033[0m %-8s %s\n' "$1" "$2"; PASS=$((PASS+1)); }
no()   { printf '\033[0;31m  FAIL\033[0m %-8s %s\n' "$1" "$2"; FAIL=$((FAIL+1)); }
skip() { printf '\033[0;33m  SKIP\033[0m %-8s %s\n' "$1" "$2"; SKIP=$((SKIP+1)); }
head_() { printf '\n\033[1;36m%s\033[0m\n' "$1"; }

# Assert that a command's output equals an expected value.
want() { # want <id> <description> <expected> <actual>
  if [ "$3" = "$4" ]; then ok "$1" "$2"; else no "$1" "$2 (expected '$3', got '$4')"; fi
}

REGION=us-east-1
CLUSTER=project-bedrock-cluster
NS=online-boutique

# ---------------------------------------------------------------------------
head_ "9.1  Standards and submission"
# ---------------------------------------------------------------------------

MISSING=""
for p in README.md submission.json grading.json architecture.png \
         terraform/backend.tf terraform/providers.tf terraform/variables.tf \
         terraform/vpc.tf terraform/eks.tf terraform/ecr.tf \
         terraform/elasticache.tf terraform/secrets.tf terraform/iam.tf \
         terraform/budget.tf terraform/outputs.tf terraform/emulator.tfvars \
         src helm-chart helm/values-eks.yaml k8s/ingress.yaml \
         monitoring/kps-values.yaml evidence/emulator-apply.txt \
         evidence/emulator-replan.txt evidence/grafana-boutique.png \
         .github/workflows/terraform.yml .github/workflows/deploy.yml; do
  [ -e "$p" ] || MISSING="$MISSING $p"
done
[ -z "$MISSING" ] && ok STD-01 "every required path exists" \
                  || no STD-01 "missing:$MISSING"

if python3 -c "
import json,sys
d=json.load(open('submission.json'))
need={'student_id','full_name','aws_account_id','github_repo','store_url'}
sys.exit(0 if need<=set(d) and not any('REPLACE_ME' in str(v) for v in d.values()) else 1)
" 2>/dev/null; then
  ACCT_FILE=$(python3 -c "import json;print(json.load(open('submission.json'))['aws_account_id'])")
  ACCT_REAL=$(aws sts get-caller-identity --query Account --output text)
  want STD-02 "submission.json complete and account matches" "$ACCT_REAL" "$ACCT_FILE"
else
  no STD-02 "submission.json is missing keys or still has REPLACE_ME in it"
fi

if [ -f grading.json ]; then
  python3 - <<'PY'
import json,sys
want={"region","cluster_name","cluster_endpoint","vpc_id",
      "ecr_repository_prefix","redis_endpoint","redis_secret_name",
      "github_actions_role_arn"}
d=json.load(open("grading.json"))
got=set(d)
sens=[k for k,v in d.items() if isinstance(v,dict) and v.get("sensitive")]
if got==want and not sens:
    print("  \033[0;32mPASS\033[0m STD-03   grading.json has exactly the 8 outputs, none sensitive")
else:
    extra, miss = got-want, want-got
    print(f"  \033[0;31mFAIL\033[0m STD-03   extra={sorted(extra)} missing={sorted(miss)} sensitive={sens}")
PY
else
  no STD-03 "grading.json not generated yet (terraform output -json > ../grading.json)"
fi

TAGGED=0; UNTAGGED=""
VPC_ID=$(aws ec2 describe-vpcs --filters Name=tag:Name,Values=project-bedrock-vpc \
  --query 'Vpcs[0].VpcId' --output text 2>/dev/null)
for pair in \
  "vpc:$(aws ec2 describe-vpcs --vpc-ids "$VPC_ID" --query "Vpcs[0].Tags[?Key=='Project'].Value|[0]" --output text 2>/dev/null)" \
  "cluster:$(aws eks describe-cluster --name $CLUSTER --query 'cluster.tags.Project' --output text 2>/dev/null)" \
  "nodegroup:$(aws eks describe-nodegroup --cluster-name $CLUSTER --nodegroup-name bedrock-nodes --query 'nodegroup.tags.Project' --output text 2>/dev/null)" \
  "secret:$(aws secretsmanager describe-secret --secret-id project-bedrock/cart-redis --query "Tags[?Key=='Project'].Value|[0]" --output text 2>/dev/null)" \
  ; do
  name=${pair%%:*}; val=${pair#*:}
  if [ "$val" = "barakat-2026-capstone" ]; then TAGGED=$((TAGGED+1)); else UNTAGGED="$UNTAGGED $name"; fi
done
[ -z "$UNTAGGED" ] && ok STD-04 "Project tag present on the sampled resources" \
                   || no STD-04 "missing the Project tag on:$UNTAGGED"

# ---------------------------------------------------------------------------
head_ "9.2  Rehearsal on the AWS Emulator"
# ---------------------------------------------------------------------------

grep -qE 'variable\s+"use_emulator"' terraform/variables.tf \
  && grep -q 'use_emulator = true' terraform/emulator.tfvars \
  && ok EMU-01 "use_emulator declared and set in emulator.tfvars" \
  || no EMU-01 "use_emulator is not declared or emulator.tfvars does not set it"

grep -q 'dynamic "endpoints"' terraform/providers.tf \
  && grep -q '127.0.0.1:9297' terraform/variables.tf terraform/providers.tf \
  && ok EMU-02 "dynamic endpoints block points at the emulator" \
  || no EMU-02 "no dynamic endpoints block pointing at 127.0.0.1:9297"

if [ -f evidence/emulator-apply.txt ]; then
  grep -q "Apply complete!" evidence/emulator-apply.txt \
    && grep -q "project-bedrock-cluster" evidence/emulator-apply.txt \
    && ok EMU-03 "apply log complete and mentions the cluster" \
    || no EMU-03 "apply log is missing 'Apply complete!' or the cluster name"
else
  no EMU-03 "evidence/emulator-apply.txt does not exist"
fi

[ -f evidence/emulator-replan.txt ] && grep -q "No changes." evidence/emulator-replan.txt \
  && ok EMU-04 "re-plan is clean" \
  || no EMU-04 "evidence/emulator-replan.txt missing or not 'No changes.'"

if git ls-files --error-unmatch terraform/emulator_override.tf >/dev/null 2>&1 \
   || git ls-files | grep -qE 'emulator\.tfstate'; then
  no EMU-05 "emulator override or state file IS committed - remove it from git"
else
  ok EMU-05 "emulator override and state files are not committed"
fi

# ---------------------------------------------------------------------------
head_ "9.3  Infrastructure"
# ---------------------------------------------------------------------------

CIDR=$(aws ec2 describe-vpcs --vpc-ids "$VPC_ID" --query 'Vpcs[0].CidrBlock' --output text 2>/dev/null)
want INF-01 "VPC project-bedrock-vpc with CIDR 10.0.0.0/16" "10.0.0.0/16" "$CIDR"

SUBNET_N=$(aws ec2 describe-subnets --filters Name=vpc-id,Values="$VPC_ID" \
  --query 'length(Subnets)' --output text 2>/dev/null)
ELB_N=$(aws ec2 describe-subnets --filters Name=vpc-id,Values="$VPC_ID" \
  Name=tag:kubernetes.io/role/elb,Values=1 --query 'length(Subnets)' --output text 2>/dev/null)
INT_N=$(aws ec2 describe-subnets --filters Name=vpc-id,Values="$VPC_ID" \
  Name=tag:kubernetes.io/role/internal-elb,Values=1 --query 'length(Subnets)' --output text 2>/dev/null)
[ "$SUBNET_N" = "4" ] && [ "$ELB_N" = "2" ] && [ "$INT_N" = "2" ] \
  && ok INF-02 "4 subnets, 2 elb-tagged, 2 internal-elb-tagged" \
  || no INF-02 "subnets=$SUBNET_N elb=$ELB_N internal-elb=$INT_N (want 4/2/2)"

NAT_N=$(aws ec2 describe-nat-gateways --filter Name=vpc-id,Values="$VPC_ID" \
  Name=state,Values=available --query 'length(NatGateways)' --output text 2>/dev/null)
want INF-03 "exactly one available NAT gateway" "1" "$NAT_N"

read -r STATUS VERSION SUPPORT AUTHMODE <<<"$(aws eks describe-cluster --name $CLUSTER \
  --query 'cluster.[status,version,upgradePolicy.supportType,accessConfig.authenticationMode]' \
  --output text 2>/dev/null)"
[ "$STATUS" = "ACTIVE" ] && [ "$VERSION" = "1.37" ] && [ "$SUPPORT" = "STANDARD" ] && [ "$AUTHMODE" = "API" ] \
  && ok INF-04 "cluster ACTIVE 1.37 STANDARD API" \
  || no INF-04 "got status=$STATUS version=$VERSION support=$SUPPORT auth=$AUTHMODE"

LOGS=$(aws eks describe-cluster --name $CLUSTER \
  --query "cluster.logging.clusterLogging[?enabled==\`true\`].types[]" --output text 2>/dev/null | tr '\t' '\n' | sort | tr '\n' ' ')
[[ "$LOGS" == *api* && "$LOGS" == *audit* && "$LOGS" == *authenticator* ]] \
  && ok INF-05 "control plane logging: $LOGS" \
  || no INF-05 "control plane logging is '$LOGS' (want api, audit, authenticator)"

read -r NGSTATUS NGTYPE NGAMI NGMIN NGDES NGMAX <<<"$(aws eks describe-nodegroup \
  --cluster-name $CLUSTER --nodegroup-name bedrock-nodes \
  --query 'nodegroup.[status,instanceTypes[0],amiType,scalingConfig.minSize,scalingConfig.desiredSize,scalingConfig.maxSize]' \
  --output text 2>/dev/null)"
[ "$NGSTATUS" = "ACTIVE" ] && [ "$NGTYPE" = "t3.medium" ] && [ "$NGAMI" = "AL2023_x86_64_STANDARD" ] \
  && [ "$NGMIN" = "2" ] && [ "$NGDES" = "3" ] && [ "$NGMAX" = "3" ] \
  && ok INF-06 "node group ACTIVE t3.medium AL2023 2/3/3" \
  || no INF-06 "got $NGSTATUS $NGTYPE $NGAMI $NGMIN/$NGDES/$NGMAX"

grep -q 'key *= *"project-bedrock/terraform.tfstate"' terraform/backend.tf \
  && grep -q 'use_lockfile *= *true' terraform/backend.tf \
  && ! grep -q '<student-id>' terraform/backend.tf \
  && [ -z "$(git ls-files | grep -E '\.tfstate$' || true)" ] \
  && ok INF-07 "backend.tf correct and no tfstate committed" \
  || no INF-07 "backend.tf still has <student-id>, wrong key/lockfile, or a tfstate is committed"

BUDGET=$(aws budgets describe-budget --account-id "$(aws sts get-caller-identity --query Account --output text)" \
  --budget-name bedrock-budget --query 'Budget.BudgetLimit.Amount' --output text 2>/dev/null)
[ "${BUDGET%%.*}" = "20" ] && ok INF-08 "bedrock-budget exists at \$20" \
                          || no INF-08 "bedrock-budget limit is '$BUDGET'"

# ---------------------------------------------------------------------------
head_ "9.4  Data layer"
# ---------------------------------------------------------------------------

read -r RSTATUS RENGINE RTYPE RNODES <<<"$(aws elasticache describe-cache-clusters \
  --cache-cluster-id bedrock-cart-redis \
  --query 'CacheClusters[0].[CacheClusterStatus,Engine,CacheNodeType,NumCacheNodes]' \
  --output text 2>/dev/null)"
RTRANSIT=$(aws elasticache describe-cache-clusters --cache-cluster-id bedrock-cart-redis \
  --query 'CacheClusters[0].TransitEncryptionEnabled' --output text 2>/dev/null)
[ "$RSTATUS" = "available" ] && [ "$RENGINE" = "redis" ] && [ "$RTYPE" = "cache.t4g.micro" ] \
  && [ "$RNODES" = "1" ] && [ "$RTRANSIT" != "True" ] \
  && ok DAT-01 "redis available, cache.t4g.micro, 1 node, no transit encryption" \
  || no DAT-01 "got $RSTATUS/$RENGINE/$RTYPE/$RNODES transit=$RTRANSIT"

SG_NAME=$(aws elasticache describe-cache-clusters --cache-cluster-id bedrock-cart-redis \
  --query 'CacheClusters[0].CacheSubnetGroupName' --output text 2>/dev/null)
want DAT-02 "uses subnet group bedrock-cache-subnets" "bedrock-cache-subnets" "$SG_NAME"

CACHE_SG=$(aws ec2 describe-security-groups --filters Name=group-name,Values=bedrock-cache-sg \
  --query 'SecurityGroups[0].GroupId' --output text 2>/dev/null)
OPEN=$(aws ec2 describe-security-group-rules --filters Name=group-id,Values="$CACHE_SG" \
  --query "length(SecurityGroupRules[?CidrIpv4=='0.0.0.0/0'])" --output text 2>/dev/null)
VPCRULE=$(aws ec2 describe-security-group-rules --filters Name=group-id,Values="$CACHE_SG" \
  --query "length(SecurityGroupRules[?CidrIpv4=='10.0.0.0/16' && FromPort==\`6379\`])" --output text 2>/dev/null)
[ "$OPEN" = "0" ] && [ "$VPCRULE" != "0" ] \
  && ok DAT-03 "6379 from 10.0.0.0/16 only, no 0.0.0.0/0" \
  || no DAT-03 "open-to-world rules=$OPEN vpc 6379 rules=$VPCRULE"

aws secretsmanager describe-secret --secret-id project-bedrock/cart-redis >/dev/null 2>&1 \
  && ok DAT-04 "secret project-bedrock/cart-redis exists" \
  || no DAT-04 "secret not found"

REDIS_EP=$(terraform -chdir=terraform output -raw redis_endpoint 2>/dev/null)
ACTUAL_ADDR=$(kubectl get deploy cartservice -n $NS \
  -o jsonpath='{.spec.template.spec.containers[0].env[?(@.name=="REDIS_ADDR")].value}' 2>/dev/null)
REDIS_POD=$(kubectl get deploy redis-cart -n $NS --ignore-not-found -o name 2>/dev/null)
[ "$ACTUAL_ADDR" = "${REDIS_EP}:6379" ] && [ -z "$REDIS_POD" ] \
  && ok DAT-05 "cartservice points at ElastiCache and there is no redis-cart deployment" \
  || no DAT-05 "REDIS_ADDR='$ACTUAL_ADDR' want '${REDIS_EP}:6379'; redis-cart='$REDIS_POD'"

if [ -n "$REDIS_EP" ]; then
  HITS=$(git grep -l -F "$REDIS_EP" -- . ':!grading.json' 2>/dev/null | tr '\n' ' ')
  [ -z "$HITS" ] && ok DAT-06 "the Redis endpoint appears nowhere but grading.json" \
                 || no DAT-06 "endpoint leaked into: $HITS"
else
  skip DAT-06 "could not read redis_endpoint from terraform output"
fi

# ---------------------------------------------------------------------------
head_ "9.5  Images and ECR"
# ---------------------------------------------------------------------------

SERVICES="adservice cartservice checkoutservice currencyservice emailservice frontend loadgenerator paymentservice productcatalogservice recommendationservice shippingservice"
MISSING_REPO=""
for s in $SERVICES; do
  SCAN=$(aws ecr describe-repositories --repository-names "project-bedrock/$s" \
    --query 'repositories[0].imageScanningConfiguration.scanOnPush' --output text 2>/dev/null)
  LIFE=$(aws ecr get-lifecycle-policy --repository-name "project-bedrock/$s" \
    --query 'lifecyclePolicyText' --output text 2>/dev/null)
  [ "$SCAN" = "True" ] && [ -n "$LIFE" ] || MISSING_REPO="$MISSING_REPO $s"
done
[ -z "$MISSING_REPO" ] && ok IMG-01 "11 repositories with scan-on-push and a lifecycle policy" \
                       || no IMG-01 "problems with:$MISSING_REPO"

PREFIX=$(terraform -chdir=terraform output -raw ecr_repository_prefix 2>/dev/null)
NON_ECR=$(kubectl get pods -n $NS -o jsonpath='{range .items[*]}{range .spec.containers[*]}{.image}{"\n"}{end}{range .spec.initContainers[*]}{.image}{"\n"}{end}{end}' 2>/dev/null \
  | grep -v "^$PREFIX/" | sort -u | tr '\n' ' ')
[ -z "$NON_ECR" ] && ok IMG-02 "every container (and init container) comes from ECR" \
                  || no IMG-02 "not from ECR: $NON_ECR"

TAGS=$(kubectl get pods -n $NS -o jsonpath='{range .items[*]}{range .spec.containers[*]}{.image}{"\n"}{end}{end}' 2>/dev/null \
  | sed 's/.*://' | sort -u)
NTAGS=$(echo "$TAGS" | grep -c . )
TAG=$(echo "$TAGS" | head -1)
if [ "$NTAGS" = "1" ] && [ ${#TAG} = 40 ] && git cat-file -e "$TAG" 2>/dev/null \
   && git merge-base --is-ancestor "$TAG" origin/main 2>/dev/null; then
  ok IMG-03 "all images on one 40-char SHA that is on main: ${TAG:0:12}..."
else
  no IMG-03 "distinct tags=$NTAGS tag='$TAG' (must be one 40-char commit SHA on main)"
fi

BAD_ARCH=""
for s in $SERVICES; do
  A=$(aws ecr describe-images --repository-name "project-bedrock/$s" --image-ids imageTag="$TAG" \
    --query 'imageDetails[0].imageManifestMediaType' --output text 2>/dev/null)
  [ -n "$A" ] || BAD_ARCH="$BAD_ARCH $s"
done
[ -z "$BAD_ARCH" ] && ok IMG-04 "every image for the running tag is present in ECR" \
                   || no IMG-04 "missing in ECR for tag $TAG:$BAD_ARCH"

# ---------------------------------------------------------------------------
head_ "9.6  Application and ingress"
# ---------------------------------------------------------------------------

NOT_READY=$(kubectl get deploy -n $NS -o json 2>/dev/null \
  | python3 -c "
import json,sys
d=json.load(sys.stdin)
bad=[i['metadata']['name'] for i in d['items']
     if i['status'].get('readyReplicas',0) != i['spec']['replicas']]
print(' '.join(bad))
" 2>/dev/null)
NDEPLOY=$(kubectl get deploy -n $NS --no-headers 2>/dev/null | wc -l | tr -d ' ')
[ "$NDEPLOY" = "11" ] && [ -z "$NOT_READY" ] \
  && ok APP-01 "11 deployments, all replicas ready" \
  || no APP-01 "deployments=$NDEPLOY not-ready: $NOT_READY"

LBC_READY=$(kubectl get deploy aws-load-balancer-controller -n kube-system \
  -o jsonpath='{.status.readyReplicas}' 2>/dev/null)
LBC_ANN=$(kubectl get sa aws-load-balancer-controller -n kube-system \
  -o jsonpath='{.metadata.annotations.eks\.amazonaws\.com/role-arn}' 2>/dev/null)
[ -n "$LBC_READY" ] && [ "$LBC_READY" != "0" ] && [ -z "$LBC_ANN" ] \
  && ok APP-02 "controller ready, service account has no IRSA annotation" \
  || no APP-02 "ready='$LBC_READY' annotation='$LBC_ANN'"

ING_CLASS=$(kubectl get ingress boutique-ingress -n $NS -o jsonpath='{.spec.ingressClassName}' 2>/dev/null)
ING_HOST=$(kubectl get ingress boutique-ingress -n $NS \
  -o jsonpath='{.status.loadBalancer.ingress[0].hostname}' 2>/dev/null)
LB_SVC=$(kubectl get svc -n $NS -o jsonpath='{.items[?(@.spec.type=="LoadBalancer")].metadata.name}' 2>/dev/null)
STORE=$(python3 -c "import json;print(json.load(open('submission.json'))['store_url'])" 2>/dev/null)
[ "$ING_CLASS" = "alb" ] && [ -n "$ING_HOST" ] && [ -z "$LB_SVC" ] && [[ "$STORE" == *"$ING_HOST"* ]] \
  && ok APP-03 "ingress class alb, address matches store_url, no LoadBalancer Service" \
  || no APP-03 "class='$ING_CLASS' host='$ING_HOST' store_url='$STORE' lb-services='$LB_SVC'"

CODE=$(curl -s -o /dev/null -w '%{http_code}' --max-time 15 "http://${ING_HOST}/_healthz" 2>/dev/null)
want APP-04 "GET /_healthz through the ALB" "200" "$CODE"

skip APP-05 "end-to-end shopping - open http://${ING_HOST}, add to cart, check out"

# ---------------------------------------------------------------------------
head_ "9.8  CI/CD  (the repository half; run history is checked on GitHub)"
# ---------------------------------------------------------------------------

if grep -q 'id-token: write' .github/workflows/terraform.yml \
   && grep -q 'id-token: write' .github/workflows/deploy.yml \
   && grep -q 'role-to-assume' .github/workflows/terraform.yml \
   && grep -q 'role-to-assume' .github/workflows/deploy.yml \
   && ! grep -rqiE 'aws-access-key-id' .github/workflows/; then
  ok CI-01 "both workflows use OIDC and contain no static-key input"
else
  no CI-01 "a workflow is missing id-token/role-to-assume, or mentions a static key input"
fi

TRUST=$(aws iam get-role --role-name bedrock-github-actions \
  --query 'Role.AssumeRolePolicyDocument' --output json 2>/dev/null)
if echo "$TRUST" | grep -q 'token.actions.githubusercontent.com' \
   && echo "$TRUST" | grep -q 'sts.amazonaws.com' \
   && echo "$TRUST" | grep -qE 'repo:[^:]+/[^:]+:'; then
  ok CI-02 "OIDC trust policy scoped to the repository with aud sts.amazonaws.com"
else
  no CI-02 "trust policy is missing the issuer, audience or repository condition"
fi

skip CI-03 "merged PR with a '### Terraform plan' comment - check on GitHub"
skip CI-04 "terraform.yml apply on main using environment production - check on GitHub"
skip CI-05 "latest deploy.yml run on main succeeded with this SHA - check on GitHub"

# ---------------------------------------------------------------------------
head_ "9.9  Monitoring"
# ---------------------------------------------------------------------------

KPS_BAD=$(kubectl get pods -n monitoring --no-headers 2>/dev/null \
  | awk '$3!="Running" && $3!="Completed" {print $1}' | tr '\n' ' ')
KPS_N=$(kubectl get pods -n monitoring --no-headers 2>/dev/null | wc -l | tr -d ' ')
[ "$KPS_N" != "0" ] && [ -z "$KPS_BAD" ] \
  && ok MON-01 "$KPS_N pods in monitoring, all Running" \
  || no MON-01 "pods=$KPS_N not running: $KPS_BAD"

grep -q 'initialDelaySeconds: 120' monitoring/kps-values.yaml \
  && grep -q '512Mi' monitoring/kps-values.yaml \
  && ok MON-02 "kps-values.yaml sets the 120s delay and 512Mi limit" \
  || no MON-02 "kps-values.yaml is missing the liveness delay or the memory limit"

[ -s evidence/grafana-boutique.png ] && ok MON-03 "evidence/grafana-boutique.png is present" \
                                     || no MON-03 "evidence/grafana-boutique.png missing or empty"

# ---------------------------------------------------------------------------
head_ "9.10  Documentation"
# ---------------------------------------------------------------------------

EXPECTED="## Architecture
## Prerequisites
## Rehearsal on the AWS Emulator
## Deploy
## Pipeline
## Teardown"
ACTUAL=$(grep -E '^## ' README.md | head -6)
[ "$EXPECTED" = "$ACTUAL" ] && ok DOC-01 "the six headings are present and in order" \
                            || no DOC-01 "heading order is wrong; got: $(echo "$ACTUAL" | tr '\n' '|')"

python3 - <<'PY'
import re,sys
t=open("README.md").read()
sec=t.split("## Teardown",1)
if len(sec)<2:
    print("  \033[0;31mFAIL\033[0m DOC-02   no Teardown section"); sys.exit()
body=sec[1]
i=body.find("ingress.yaml"); d=body.find("terraform destroy")
if 0 <= i < d:
    print("  \033[0;32mPASS\033[0m DOC-02   Ingress deletion is listed before terraform destroy")
else:
    print(f"  \033[0;31mFAIL\033[0m DOC-02   ingress at {i}, destroy at {d}")
PY

skip DOC-03 "architecture.png contents - checked by hand"

# ---------------------------------------------------------------------------
printf '\n\033[1m%s\033[0m\n' "----------------------------------------"
printf '  passed %s   failed %s   manual %s\n' "$PASS" "$FAIL" "$SKIP"
echo
echo "Still to check by hand:"
echo "  DEV-01..06   run ./scripts/check-dev-access.sh with the dev profile"
echo "  APP-05       shop end to end through the ALB"
echo "  MON-03       the Grafana screenshot really shows the 11 Boutique pods"
echo "  DOC-03       the diagram shows every component listed in 8.2"
[ "$FAIL" = "0" ]
