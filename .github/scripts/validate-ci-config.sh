#!/usr/bin/env bash

# Validate the repository's GitHub configuration against the current tree.
#
# This complements actionlint (workflow semantics) and shellcheck (script
# syntax): it checks the local cross-references that those tools cannot see,
# such as reusable workflow targets, local script paths, Dependabot
# directories, and CI coverage for every implementation/app directory.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/../.." && pwd)"
cd "${REPO_ROOT}"

ERRORS=0

error() {
    echo "[ERROR] $*" >&2
    ERRORS=$((ERRORS + 1))
}

info() {
    echo "[INFO] $*"
}

if ! command -v yq >/dev/null 2>&1; then
    echo "[ERROR] yq is required to validate GitHub YAML configuration" >&2
    exit 1
fi

info "Validating YAML syntax under .github/ ..."
while IFS= read -r -d '' file; do
    if ! yq eval '.' "${file}" >/dev/null 2>&1; then
        error "Invalid YAML: ${file}"
    fi
done < <(find .github -type f \( -name '*.yml' -o -name '*.yaml' \) -print0)

info "Checking reusable workflow targets ..."
mapfile -t workflow_refs < <(
    grep -rhoE 'uses:[[:space:]]*\./\.github/workflows/[A-Za-z0-9._/-]+\.ya?ml' .github/workflows \
        | sed -E 's#^uses:[[:space:]]*\./##' | sort -u
)
for ref in "${workflow_refs[@]}"; do
    if [[ ! -f "${ref}" ]]; then
        error "Reusable workflow target does not exist: ${ref}"
    fi
done

info "Checking local script references ..."
mapfile -t script_refs < <(
    grep -rhoE '\.github/scripts/[A-Za-z0-9._/-]+\.sh' .github | sort -u
)
for ref in "${script_refs[@]}"; do
    if [[ ! -f "${ref}" ]]; then
        error "Referenced script does not exist: ${ref}"
    fi
done

info "Checking Dependabot directories ..."
mapfile -t dependabot_dirs < <(
    yq eval '.updates[].directory' .github/dependabot.yml \
        | sed -E 's#^/##; s#/$##' | sort -u
)
for dir in "${dependabot_dirs[@]}"; do
    if [[ "${dir}" == "null" || -z "${dir}" ]]; then
        continue
    fi
    if [[ ! -d "${dir}" ]]; then
        error "Dependabot directory does not exist: ${dir}"
    fi
done

info "Checking Dependabot coverage for current implementations and apps ..."
required_dependabot_dirs=(
    hello-grpc-nodejs
    hello-grpc-ts
    hello-grpc-python
    hello-grpc-csharp
    hello-grpc-dart
    hello-grpc-go
    hello-grpc-java
    hello-grpc-kotlin
    hello-grpc-php
    hello-grpc-rust
    hello-grpc-swift
    hello-grpc-app/hello-grpc-flutter
    hello-grpc-app/hello-grpc-tauri
    hello-grpc-app/hello-grpc-dioxus
    hello-grpc-app/hello-grpc-electrobun
    hello-grpc-app/hello-grpc-gateway
    docker
)
for required in "${required_dependabot_dirs[@]}"; do
    if ! printf '%s\n' "${dependabot_dirs[@]}" | grep -qx "${required}"; then
        error "No Dependabot entry for: ${required}"
    fi
done

info "Checking CI coverage for every app directory ..."
required_apps=(
    hello-grpc-app/hello-grpc-flutter
    hello-grpc-app/hello-grpc-tauri
    hello-grpc-app/hello-grpc-dioxus
    hello-grpc-app/hello-grpc-electrobun
    hello-grpc-app/hello-grpc-gateway
)
for app in "${required_apps[@]}"; do
    if [[ ! -f "${app}/README.md" && ! -d "${app}" ]]; then
        error "App directory does not exist: ${app}"
        continue
    fi
    if ! grep -q "${app}" .github/workflows/build-test.yml; then
        error "App is not covered by .github/workflows/build-test.yml: ${app}"
    fi
done

info "Checking CI coverage for every language implementation ..."
required_languages=(
    cpp csharp dart go java kotlin nodejs php python rust swift ts
)
for language in "${required_languages[@]}"; do
    if [[ ! -d "hello-grpc-${language}" ]]; then
        error "Language directory does not exist: hello-grpc-${language}"
        continue
    fi
    if ! grep -rql "hello-grpc-${language}" .github/workflows/grpc-*.yml; then
        error "Language is not covered by a grpc-*.yml workflow: hello-grpc-${language}"
    fi
done

info "Checking auto-merge wait target ..."
wait_check_name="$(yq eval '
    .jobs."automated-pr-merge".steps[]
    | select(.uses != null and (.uses | contains("wait-on-check-action")))
    | .with."check-name"
' .github/workflows/auto-merge.yml 2>/dev/null | head -n1)"
if [[ -n "${wait_check_name}" && "${wait_check_name}" != "null" ]]; then
    if ! grep -q "name: ${wait_check_name}" .github/workflows/build-test.yml; then
        error "auto-merge waits for a check that build-test.yml does not define: ${wait_check_name}"
    fi
fi

if [[ ${ERRORS} -gt 0 ]]; then
    echo "[ERROR] GitHub configuration validation failed with ${ERRORS} error(s)" >&2
    exit 1
fi

echo "[SUCCESS] GitHub configuration is consistent with the repository tree"