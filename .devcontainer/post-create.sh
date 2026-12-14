#!/usr/bin/env bash
# Dev Container を作ったときに 1 回だけ実行する(devcontainer.json の postCreateCommand)。
set -euo pipefail

sudo apt-get update -qq
sudo apt-get install -y -qq make >/dev/null

echo "==> Crossplane の CLI を bin/ に入れる"
make --no-print-directory "bin/crossplane-$(sed -n 's/^CROSSPLANE_VERSION := //p' Makefile)"

echo "==> Git の認証に GitHub CLI を使う"
if gh auth status >/dev/null 2>&1; then
  gh auth setup-git
else
  echo "警告: GitHub CLI にログインしていません(開発環境ガイド 2.6)。" >&2
fi

echo "==> Docker Engine(サーバー側)に接続できるか確認する"
if ! docker version --format 'Docker Engine {{.Server.Version}}'; then
  echo "警告: Docker Engine に接続できません(開発環境ガイド 2.4)。" >&2
fi
