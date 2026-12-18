#!/usr/bin/env bash
# Dependency acquisition only. The desired-state validator never downloads charts.
set -euo pipefail
destination="${1:?Supply the chart archive directory}"
mkdir -p "$destination"
for unit in authentik cloudnative-pg longhorn; do
  app="kubernetes/infrastructure/$unit/app"
  helm pull "$unit" --repo "$(yq -r '.spec.url' "$app/helmrepository.yaml")" \
    --version "$(yq -r '.spec.chart.spec.version' "$app/helmrelease.yaml")" \
    --destination "$destination"
done

# Fetch by digest even if the OCI tag has subsequently changed.
source_file=kubernetes/flux/repositories/bjw-s-app-template.yaml
ref=$(yq -r '.spec.url + "@" + .spec.ref.digest' "$source_file")
version=$(yq -r '.spec.ref.tag' "$source_file")
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
helm pull "$ref" --destination "$work"
archive=("$work"/*.tgz)
[[ ${#archive[@]} == 1 && -f "${archive[0]}" ]]
helm show chart "${archive[0]}" | yq -o=json '.' |
  jq -e --arg version "$version" '.name == "app-template" and .version == $version' >/dev/null
mv "${archive[0]}" "$destination/app-template-$version.tgz"
