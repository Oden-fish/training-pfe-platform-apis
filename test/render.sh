#!/usr/bin/env bash
# make test が使う。test/cases/ の各ケースで Composition を展開し(crossplane composition render)、
# 結果を XRD のスキーマで確認したうえで、期待値(expected.yaml)と比べる。
#
# ケースのディレクトリ名は <API>-<Composition>-<内容>(例: database-local-ready)。
#   xr.yaml        アプリチームが書く XR
#   observed.yaml  (任意)クラスターにすでにあるリソースの状態。作った後の様子(Ready になるか)を確かめるときに使う
#   expected.yaml  期待する結果。UPDATE=1 で作り直す(差分は git diff で確認する)
#
# どのケースにも、クラスターの設定(test/extra-resources.yaml の EnvironmentConfig platform-settings)を渡す。
# Composition が作る Provider のリソース(RDS、Cloud SQL、Helm の Release など)は、providers/*/provider.yaml の
# Provider のパッケージからスキーマを取ってきて確かめる(初回はダウンロードに時間がかかる)。
#
# Crossplane 本体と関数はコンテナで動くので、Docker が必要。
set -euo pipefail

: "${CROSSPLANE:?}" "${CROSSPLANE_VERSION:?}"
UPDATE="${UPDATE:-}"
# 実行するケース(ディレクトリ名のパターン)。例: CASES='database-*'
CASES="${CASES:-*}"
# 1 ケースの render の制限時間。render の既定(1m)では、イメージの pull が遅いときに足りないことがある
RENDER_TIMEOUT="${RENDER_TIMEOUT:-3m}"

cd "$(dirname "$0")/.."
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

crossplane_image="xpkg.crossplane.io/crossplane/crossplane:$CROSSPLANE_VERSION"

# render が使うイメージ(Crossplane 本体と関数)を先に pull しておく。
# render は pull も制限時間(--timeout)の中で行うため、CI のようにキャッシュが無い環境では、
# レジストリが遅いと pull だけで時間切れになる。ここでは、失敗したら間を空けてやり直す
pull() {
  local image="$1" i
  for i in 1 2 3; do
    if docker pull --quiet "$image" > /dev/null; then
      return 0
    fi
    echo "pull に失敗しました($i 回目): $image" >&2
    [[ $i -lt 3 ]] && sleep $((i * 10))
  done
  echo "NG: イメージを pull できません: $image" >&2
  return 1
}
echo "== イメージの pull"
for image in "$crossplane_image" $(awk '/package:/ { print $2 }' test/functions.yaml); do
  echo "$image"
  pull "$image"
done

# スキーマの取得元: このリポジトリの XRD と、Composition が使う Provider
extensions="apis$(printf ',%s' providers/*/provider.yaml)"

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
    --xrd "apis/$api/definition.yaml" --crossplane-version "$CROSSPLANE_VERSION" --timeout "$RENDER_TIMEOUT" \
    --extra-resources test/extra-resources.yaml "${args[@]}" > "$work/$name.yaml"

  # XR(status を含む)と、作った XR や Provider のリソースが、スキーマに合うか。
  # CNPG、Strimzi、Gateway API のリソースのスキーマはここでは持たないので、確認しない
  "$CROSSPLANE" resource validate "$extensions" "$work/$name.yaml" --skip-success-results \
    --crossplane-image "$crossplane_image" > "$work/$name.validate" \
    || { cat "$work/$name.validate"; failed=1; continue; }

  if [[ -n "$UPDATE" ]]; then
    cp "$work/$name.yaml" "$dir/expected.yaml"
  elif ! diff -u "$dir/expected.yaml" "$work/$name.yaml"; then
    echo "NG: $name の結果が expected.yaml と違います(意図した変更なら make test UPDATE=1 で作り直す)" >&2
    failed=1
  fi
done

exit "$failed"
