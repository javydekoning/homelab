#!/usr/bin/env bash
# Render every Argo CD app the way the repo-server does (kustomize build
# --enable-helm) and validate the result with kubeconform.
#
# The app list comes from the ApplicationSet's git generator, so this checks
# exactly what Argo deploys. Used by .github/workflows/kubeconform.yml and runs
# locally too (bash 3.2 compatible); needs kustomize, helm, kubeconform and yq.
#
# Usage: scripts/validate-manifests.sh [app-dir ...]   (default: all apps)
set -euo pipefail

cd "$(git rev-parse --show-toplevel)"

appset=k8s/argo-application-sets/kustomize-application-set.yaml
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
cache=${KUBECONFORM_CACHE:-$work/schemas}
mkdir -p "$cache"

kubeconform_args=(
  -strict
  -summary
  -cache "$cache"
  -schema-location default
  # CRDs (ExternalSecret, Certificate, PrometheusRule, ...)
  -schema-location 'https://raw.githubusercontent.com/datreeio/CRDs-catalog/main/{{.Group}}/{{.ResourceKind}}_{{.ResourceAPIVersion}}.json'
  # CRDs missing from the catalog are counted as skipped instead of failing
  -ignore-missing-schemas
)

in_ci() { [ "${GITHUB_ACTIONS:-}" = true ]; }
group_start() { if in_ci; then echo "::group::$1"; else echo "== $1"; fi; }
group_end() { if in_ci; then echo "::endgroup::"; fi; }

# Expand the generator's paths into files. Each is either a literal path or
# "<dir>/**/<file>"; like find, Argo's ** also matches zero directories.
app_files() {
  local pattern
  yq '.spec.generators[].git.files[].path' "$appset" | while IFS= read -r pattern; do
    case $pattern in
    */\*\*/*)
      find "${pattern%%/\*\*/*}" -type f -name "${pattern##*/}" -not -path '*/charts/*'
      ;;
    *)
      if [ -f "$pattern" ]; then echo "$pattern"; fi
      ;;
    esac
  done | sort -u
}

# Print Kind/name of every workload in a rendered file whose pod template
# (or, for a bare Pod, its own metadata) has no app.kubernetes.io/name label.
missing_app_label() {
  yq -N '
    select(.kind == "Deployment" or .kind == "StatefulSet" or .kind == "DaemonSet"
      or .kind == "ReplicaSet" or .kind == "Job")
    | select(.spec.template.metadata.labels["app.kubernetes.io/name"] == null)
    | .kind + "/" + .metadata.name' "$1"
  yq -N '
    select(.kind == "CronJob")
    | select(.spec.jobTemplate.spec.template.metadata.labels["app.kubernetes.io/name"] == null)
    | .kind + "/" + .metadata.name' "$1"
  yq -N '
    select(.kind == "Pod")
    | select(.metadata.labels["app.kubernetes.io/name"] == null)
    | .kind + "/" + .metadata.name' "$1"
}

if [ $# -gt 0 ]; then
  # Explicit app dirs: validate those only
  for dir in "$@"; do
    if [ -f "$dir/kustomization.yaml" ]; then echo "$dir/kustomization.yaml"; else echo "$dir/namespace.yaml"; fi
  done >"$work/apps"
else
  app_files >"$work/apps"
fi

failed=()
total=0
while IFS= read -r file <&3; do
  dir=$(dirname "$file")
  out="$work/$(echo "$dir" | tr / _).yaml"
  total=$((total + 1))
  group_start "$dir"

  if [ "$(basename "$file")" = kustomization.yaml ]; then
    if ! kustomize build --enable-helm "$dir" >"$out" 2>"$work/stderr" </dev/null; then
      cat "$work/stderr"
      group_end
      if in_ci; then echo "::error file=$file,title=kustomize build failed::$dir does not render"; fi
      failed+=("$dir (kustomize build)")
      continue
    fi
  else
    # Plain directory app (e.g. k8s/dvr for its namespace.yaml): Argo applies
    # the manifests at that level only, without recursing.
    find "$dir" -maxdepth 1 -type f \( -name '*.yaml' -o -name '*.yml' \) -exec cat {} + >"$out"
  fi

  if ! kubeconform "${kubeconform_args[@]}" "$out" </dev/null; then
    group_end
    if in_ci; then echo "::error file=$file,title=kubeconform failed::$dir has invalid manifests"; fi
    failed+=("$dir (kubeconform)")
    continue
  fi

  # Every pod needs app.kubernetes.io/name: Alloy turns it into the `app`
  # label the log alerts group by (monitoring/alloy/config.alloy). kubeconform
  # can't check this; labels are a free-form map in the schema.
  unlabelled=$(missing_app_label "$out")
  if [ -n "$unlabelled" ]; then
    echo "Pod templates without metadata.labels[app.kubernetes.io/name]:"
    while IFS= read -r workload; do echo "  $workload"; done <<<"$unlabelled"
    group_end
    if in_ci; then echo "::error file=$file,title=missing app.kubernetes.io/name::$dir: $(echo "$unlabelled" | tr '\n' ' ')"; fi
    failed+=("$dir (missing app.kubernetes.io/name)")
    continue
  fi
  group_end
done 3<"$work/apps"

if [ ${#failed[@]} -gt 0 ]; then
  echo "Failed ${#failed[@]} of $total apps:"
  printf '  %s\n' "${failed[@]}"
  exit 1
fi
echo "All $total apps rendered and validated."
