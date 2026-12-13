#!/usr/bin/env bash
# make test が使う。test/cases/ の各ケースで Composition を展開し(crossplane composition render)、
# 結果を XRD のスキーマで確認したうえで、期待値(expected.yaml)と比べる。
#
# ケースのディレクトリ名は <API>-<Composition>-<内容>(例: database-local-ready)。
#   xr.yaml        アプリチームが書く XR
#   observed.yaml  (任意)クラスターにすでにあるリソースの状態。作った後の様子(Ready になるか)を確かめるときに使う
#   expected.yaml  期待する結果。UPDATE=1 で作り直す(差分は git diff で確認する)
#
# 関数はコンテナで動くので、Docker が必要。
set -euo pipefail

: "${CROSSPLANE:?}" "${CROSSPLANE_VERSION:?}"
UPDATE="${UPDATE:-}"
# 実行するケース(ディレクトリ名のパターン)。例: CASES='database-*'
CASES="${CASES:-*}"

cd "$(dirname "$0")/.."
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

failed=0
for dir in test/cases/$CASES/; do
  name="$(basename "$dir")"
  api="${name%%-*}"
  rest="${name#*-}"
  composition="${rest%%-*}"

  args=()
  if [[ -f "$dir/observed.yaml" ]]; then
    args+=(--observed-resources "$dir/observed.yaml")
  fi

  echo "== $name(apis/$api/composition-$composition.yaml)"
  "$CROSSPLANE" composition render "$dir/xr.yaml" "apis/$api/composition-$composition.yaml" test/functions.yaml \
    --xrd "apis/$api/definition.yaml" --crossplane-version "$CROSSPLANE_VERSION" "${args[@]}" > "$work/$name.yaml"

  # XR(status を含む)が XRD のスキーマに合うか。作ったリソース(CNPG や Strimzi など)のスキーマはここでは持たないので、確認しない
  "$CROSSPLANE" resource validate apis "$work/$name.yaml" --skip-success-results \
    --crossplane-image "xpkg.crossplane.io/crossplane/crossplane:$CROSSPLANE_VERSION" > "$work/$name.validate" \
    || { cat "$work/$name.validate"; failed=1; continue; }

  if [[ -n "$UPDATE" ]]; then
    cp "$work/$name.yaml" "$dir/expected.yaml"
  elif ! diff -u "$dir/expected.yaml" "$work/$name.yaml"; then
    echo "NG: $name の結果が expected.yaml と違います(意図した変更なら make test UPDATE=1 で作り直す)" >&2
    failed=1
  fi
done

exit "$failed"
