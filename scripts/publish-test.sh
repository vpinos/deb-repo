#!/usr/bin/env bash
# Usage: publish-test.sh publish <deb-package-builder release tag>
#        publish-test.sh remove <test id>
#
# Keeps VPinOS's Test Builds list: the "tests" release of this repo, holding
# the test .debs and tests.json.asc, a JSON list signed with the repo key.
# It's not an apt repository and no cabinet has it as a source, so a test
# can be removed at any time. vpinos-core's vpinos-test-builds reads it.
#
# publish: downloads a test-<id>-<build> release made by deb-package-builder's
# "Build test ..." workflows (any package except the kernel, NVIDIA and
# vpinos-platform, whose versions only work as a set), checks it, and replaces any earlier build of the same
# test. Both: also drop tests past their expiry date.
#
# Env: VPINOS_GPG_KEY (required), VPINOS_GPG_PASSPHRASE, SOURCE_REPO, REPO,
#      DRY_RUN=1 (build and sign in .work-tests/, upload nothing)
set -euo pipefail

action="${1:-}" what="${2:-}"
source_repo="${SOURCE_REPO:-vpinos/deb-package-builder}"
repo="${REPO:-vpinos/deb-repo}"
tag=tests
list=tests.json.asc
dry_run="${DRY_RUN:-0}"
: "${VPINOS_GPG_KEY:?Set VPINOS_GPG_KEY}"
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
work="${WORKDIR:-$root/.work-tests}"

fail() { echo "$*" >&2; exit 1; }
[[ "$action" == publish || "$action" == remove ]] && [[ -n "$what" ]] \
  || fail "usage: publish-test.sh publish <release tag> | remove <test id>"

rm -rf "$work"
mkdir -p "$work/new" "$work/out"

# 1. The current list. Only "there's no list" means an empty one: any other
# failure stops here, or a network error would drop every other test.
echo '{"tests":[]}' > "$work/current.json"
assets=""
release_exists=0
if view="$(gh release view "$tag" -R "$repo" --json assets --jq '.assets[].name' 2>&1)"; then
  release_exists=1
  assets="$view"
elif [[ "$view" != *"not found"* ]]; then
  fail "Can't read the $tag release: $view"
fi
if grep -qx "$list" <<<"$assets"; then
  gh release download "$tag" -R "$repo" --pattern "$list" -D "$work"
  gpg --batch --yes --output "$work/current.json" --decrypt "$work/$list"
fi

# 2. The change.
new='null'
new_debs=()
if [[ "$action" == publish ]]; then
  gh release download "$what" -R "$source_repo" --pattern '*.deb' --pattern '*.deb.sha256' --pattern test.json -D "$work/new"
  (cd "$work/new" && sha256sum --check ./*.sha256)
  new="$(jq -c . "$work/new/test.json")"
  jq -e '(.id | test("^[a-z0-9][a-z0-9-]{0,39}$"))
    and (.package | test("^[a-z0-9][a-z0-9+.-]+$"))
    and (.package | test("^(linux-|nvidia|vpinos-(platform|kernel|nvidia))") | not)
    and (.version | contains("~dev."))
    and ([.name, .description, .source, .expires] | all(type == "string" and length > 0 and (test("[[:cntrl:]]") | not)))
    and (.expires | test("^[0-9]{4}-[0-9]{2}-[0-9]{2}$"))
    and (.debs | length > 0)' <<<"$new" >/dev/null || fail "$what: test.json isn't a valid test build."
  id="$(jq -r .id <<<"$new")"
  while IFS=$'\t' read -r arch file sha256; do
    [[ "$file" =~ ^[A-Za-z0-9][A-Za-z0-9._+-]*\.deb$ && -f "$work/new/$file" ]] || fail "$what has no $file."
    deb="$work/new/$file"
    [[ "$(sha256sum "$deb" | cut -d' ' -f1)" == "$sha256" ]] || fail "$file: checksum isn't the one in test.json."
    got="$(dpkg-deb -f "$deb" Package) $(dpkg-deb -f "$deb" Version) $(dpkg-deb -f "$deb" Architecture)"
    want="$(jq -r '"\(.package) \(.version)"' <<<"$new") $arch"
    [[ "$got" == "$want" ]] || fail "$file is '$got', but test.json says '$want'."
    new_debs+=("$deb")
  done < <(jq -r '.debs | to_entries[] | [.key, .value.file, .value.sha256] | @tsv' <<<"$new")
else
  id="$what"
  jq -e --arg id "$id" 'any(.tests[]; .id == $id)' "$work/current.json" >/dev/null || fail "There's no test '$id'."
fi
jq --arg id "$id" --argjson new "$new" --arg today "$(date -u +%F)" \
  '{tests: ([.tests[] | select(.id != $id)] + [$new | select(. != null)] | map(select(.expires >= $today)))}' \
  "$work/current.json" > "$work/out/tests.json"

# 3. Sign.
args=(--batch --yes --local-user "$VPINOS_GPG_KEY")
if [[ -n "${VPINOS_GPG_PASSPHRASE:-}" ]]; then
  args+=(--pinentry-mode loopback --passphrase-fd 3)
fi
gpg "${args[@]}" --clearsign -o "$work/out/$list" "$work/out/tests.json" 3<<<"${VPINOS_GPG_PASSPHRASE:-}"

echo "Tests offered now:"
jq -r '.tests[] | "  \(.id): \(.package) \(.version), until \(.expires)"' "$work/out/tests.json"
if [[ "$dry_run" == 1 ]]; then
  echo "DRY_RUN=1: nothing uploaded. Inspect $work."
  exit 0
fi

# 4. Publish: .debs first, then the list, then drop what it no longer names.
if (( ! release_exists )); then
  gh release create "$tag" -R "$repo" --prerelease --title "VPinOS test builds" \
    --notes "Test versions for VPinOS's Testing > Test Builds. Not an apt source; don't download by hand."
fi
(( ${#new_debs[@]} )) && gh release upload "$tag" -R "$repo" --clobber "${new_debs[@]}"
gh release upload "$tag" -R "$repo" --clobber "$work/out/$list"
keep="$(jq -r '.tests[].debs[].file' "$work/out/tests.json")"
while IFS= read -r asset; do
  [[ "$asset" == *.deb ]] && ! grep -qxF "$asset" <<<"$keep" || continue
  echo "Deleting $asset"
  gh release delete-asset "$tag" "$asset" -R "$repo" --yes
done <<<"$assets"
echo "Done."
