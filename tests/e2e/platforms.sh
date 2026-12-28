#!/usr/bin/env bash
# shellcheck shell=bash disable=SC2016,SC2086
# E2E checks: one tag for Intel and ARM: pull, build, push, remove. Sourced by tests/e2e.sh; do not run directly.

platforms_of() { d images -a --no-trunc -q "$1" | sort -u | while read -r id; do d image inspect -f '{{.Architecture}}' "$id"; done | names_of; }
# A throwaway registry in a container of this test's own engine.
mkreg() { # port-offset
  REG=127.0.0.1:$(port "$1")
  d run -d --name "e2e-preg$1" -p "$REG:5000" registry:2 >/dev/null
  wait_for 30 curl -sf --max-time 2 "http://$REG/v2/"
}
index_of() { # repository tag: "type architectures" as the registry serves it
  curl -sf --max-time 10 -H 'Accept: application/vnd.oci.image.index.v1+json, application/vnd.docker.distribution.manifest.list.v2+json, application/vnd.oci.image.manifest.v1+json, application/vnd.docker.distribution.manifest.v2+json' \
    "http://$REG/v2/$1/manifests/$2" | python3 -c '
import json,sys
m=json.load(sys.stdin); print(*sorted(x["platform"]["architecture"] for x in m.get("manifests",[])) or ["single"])'
}
arch_ctx() { # prints a context whose image says which CPU built it
  local c; c=$(mkctx)
  printf 'FROM %s\nARG TARGETARCH\nRUN echo "$TARGETARCH $(uname -m)" >/arch\nCMD ["cat","/arch"]\n' "$IMG" >"$c/Dockerfile"
  echo "$c"
}

t_pulling_intel_keeps_the_arm_image_under_the_same_tag() {
  d pull -q --platform linux/amd64 "$IMG" >/dev/null
  eq "$(platforms_of "$IMG")" "amd64 arm64 "
  eq "$(d image inspect -f '{{.Architecture}}' "$IMG")" arm64
  eq "$(d image inspect --platform linux/amd64 -f '{{.Architecture}}' "$IMG")" amd64
  eq "$(d run --rm "$IMG" uname -m)" aarch64
  eq "$(d run --rm --pull never --platform linux/amd64 "$IMG" uname -m)" x86_64
  d pull -q "$IMG" >/dev/null
  eq "$(platforms_of "$IMG")" "amd64 arm64 "
  fails d run --rm --pull never --platform linux/s390x "$IMG" true
  d tag "$IMG" e2e/second-name:1
  eq "$(d images --format '{{.Repository}}:{{.Tag}}' "$IMG")" "$IMG"
  d rmi e2e/second-name:1 >/dev/null
  d rmi --platform linux/amd64 "$IMG" >/dev/null
  eq "$(platforms_of "$IMG")" "arm64 "
}

t_build_for_intel_runs_its_steps_on_an_intel_base() {
  unset BUILDX_NO_DEFAULT_ATTESTATIONS
  d build -q --platform linux/amd64 -t e2e/intel:1 "$(arch_ctx)" >/dev/null
  eq "$(d image inspect -f '{{.Architecture}}' e2e/intel:1)" amd64
  eq "$(d run --rm e2e/intel:1)" "amd64 x86_64"
  drop_intel
  # When the registry is gone, the ARM version of a base is not used in place of the Intel one.
  mkreg 186
  d tag "$IMG" "$REG/e2e/base:1"; d push -q --platform linux/arm64 "$REG/e2e/base:1" >/dev/null; d rm -f e2e-preg186 >/dev/null
  local c out; c=$(mkctx); printf 'FROM %s\nRUN true\n' "$REG/e2e/base:1" >"$c/Dockerfile"
  out=$(d build --platform linux/amd64 -t e2e/wrong:1 "$c" 2>&1) && { echo "an ARM base went into an Intel image"; return 1; }
  has "$out" "could not be pulled for linux/amd64"
  eq "$(platforms_of "$REG/e2e/base:1")" "arm64 "
}

t_compose_service_for_intel_is_not_pulled_again() {
  local c out; c=$(mkctx)
  printf 'services:\n  a:\n    image: %s\n    platform: linux/amd64\n    command: ["uname","-m"]\n' "$IMG" >"$c/compose.yaml"
  d pull -q --platform linux/amd64 "$IMG" >/dev/null
  out=$(d compose -p e2e-intel -f "$c/compose.yaml" up --pull never 2>&1); has "$out" x86_64
  out=$(d compose -p e2e-intel -f "$c/compose.yaml" up 2>&1); lacks "$out" Pull
  d compose -p e2e-intel -f "$c/compose.yaml" down >/dev/null 2>&1
  drop_intel
}

t_build_for_intel_and_arm_keeps_both_and_pushes_one_tag() {
  unset BUILDX_NO_DEFAULT_ATTESTATIONS
  mkreg 187
  local id out ref=$REG/e2e/both
  id=$(d build -q --platform linux/amd64,linux/arm64 -t e2e/both:1 "$(arch_ctx)")
  eq "$(platforms_of e2e/both:1)" "amd64 arm64 "
  eq "$(d run --rm "$id")" "arm64 aarch64"
  eq "$(d run --rm e2e/both:1)" "arm64 aarch64"
  eq "$(d run --rm --platform linux/amd64 e2e/both:1)" "amd64 x86_64"
  d tag e2e/both:1 "$ref:1"
  eq "$(platforms_of "$ref:1")" "amd64 arm64 "
  out=$(d push "$ref:1"); has "$out" "digest: sha256:"
  eq "$(index_of e2e/both 1)" "amd64 arm64"
  d push -q --platform linux/amd64 "$ref:1" >/dev/null
  eq "$(index_of e2e/both 1)" single
  d push -q "$ref:1" >/dev/null
  # Gone from here, both come back from the registry, and pushing what was pulled keeps its digest.
  d rmi "$ref:1" e2e/both:1 >/dev/null
  fails d image inspect "$ref:1"
  eq "$(d run --rm --platform linux/amd64 "$ref:1")" "amd64 x86_64"
  eq "$(d run --rm --platform linux/arm64 "$ref:1")" "arm64 aarch64"
  eq "$(platforms_of "$ref:1")" "amd64 arm64 "
  has "$(d push "$ref:1")" "$(d image inspect -f '{{index .RepoDigests 0}}' "$ref:1" | cut -d@ -f2)"
  # A plain build takes the tag for itself, as it always has.
  d build -q -t "$ref:1" "$(arch_ctx)" >/dev/null
  eq "$(platforms_of "$ref:1")" "arm64 "
  drop_intel
}

t_build_with_push_signs_in_and_pushes_every_platform() {
  unset BUILDX_NO_DEFAULT_ATTESTATIONS
  authreg 188
  local c out meta=$WORK/push-meta.json; c=$(arch_ctx)
  out=$(d build --push --platform linux/amd64,linux/arm64 -t "$REG/e2e/direct:1" "$c" 2>&1) && { echo "pushed without a sign-in"; return 1; }
  has "$out" "$REG/e2e/direct"
  d login -u "$RUSER" -p "$RPASS" "$REG" >/dev/null
  d build -q --push --platform linux/amd64,linux/arm64 --metadata-file "$meta" -t "$REG/e2e/direct:1" "$c" >/dev/null
  d rmi "$REG/e2e/direct:1" >/dev/null
  eq "$(d run --rm --platform linux/amd64 "$REG/e2e/direct:1")" "amd64 x86_64"
  eq "$(d run --rm --platform linux/arm64 "$REG/e2e/direct:1")" "arm64 aarch64"
  has "$(d image inspect -f '{{json .RepoDigests}}' "$REG/e2e/direct:1")" "$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["containerimage.digest"])' "$meta")"
  d logout "$REG" >/dev/null
  drop_intel
}

t_build_refuses_records_it_cannot_store() {
  unset BUILDX_NO_DEFAULT_ATTESTATIONS
  local out; out=$(d build --sbom=true -t e2e/sbom:1 "$(arch_ctx)" 2>&1) && { echo "the record was dropped without a word"; return 1; }
  has "$out" "cannot store the sbom record"
}

t_build_writes_an_archive_file_with_its_records() {
  unset BUILDX_NO_DEFAULT_ATTESTATIONS
  local c; c=$(arch_ctx)
  d build -q --provenance=true --platform linux/amd64,linux/arm64 --output "type=oci,dest=$WORK/both.tar" "$c" >/dev/null
  has "$(tar -tf "$WORK/both.tar")" index.json
  d build -q -t e2e/file:1 --output "type=docker,dest=$WORK/one.tar" "$c" >/dev/null
  has "$(d load -i "$WORK/one.tar")" "Loaded image: e2e/file:1"
  drop_intel
}
