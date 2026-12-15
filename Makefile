# 共通のターゲット。CI(GitHub Actions と Tekton)も、このターゲットを呼ぶだけにする。
SHELL := /bin/bash
.SHELLFLAGS := -eu -o pipefail -c
.DEFAULT_GOAL := help

PACKAGE := platform-apis
CLUSTER_NAME ?= pfe
CONTEXT := kind-$(CLUSTER_NAME)

# パッケージの push 先(例: docker.io/<namespace>)
REGISTRY ?=
# パッケージのバージョン(OCI のタグ。SemVer でなければならない)。
# タグ v1.2.3 のコミットでは v1.2.3、それ以外では v0.0.0-sha-<短い SHA>(開発版)
GIT_TAG := $(shell git describe --tags --exact-match --match 'v[0-9]*.[0-9]*.[0-9]*' 2>/dev/null)
VERSION ?= $(if $(GIT_TAG),$(GIT_TAG),v0.0.0-sha-$(shell git rev-parse --short HEAD 2>/dev/null || echo dev))
DIST := $(CURDIR)/dist
XPKG := $(DIST)/$(PACKAGE)-$(VERSION).xpkg

# Crossplane の CLI。バージョンは training-pfe-workshop の versions.env(CROSSPLANE_VERSION)に合わせる。
# クラスターの Crossplane と同じバージョンを使う。CI でも同じものを使うために bin/ に入れる
CROSSPLANE_VERSION := v2.5.0
LOCALBIN := $(CURDIR)/bin
CROSSPLANE := $(LOCALBIN)/crossplane-$(CROSSPLANE_VERSION)
# Crossplane の組み込みのスキーマ(XRD の検証に使う)
CROSSPLANE_IMAGE := xpkg.crossplane.io/crossplane/crossplane:$(CROSSPLANE_VERSION)

.PHONY: help
help: ## ターゲットの一覧を表示する
	@awk 'BEGIN {FS = ":.*##"} /^[a-zA-Z0-9_-]+:.*##/ { printf "  \033[36m%-16s\033[0m %s\n", $$1, $$2 }' $(MAKEFILE_LIST)

.PHONY: lint
lint: $(CROSSPLANE) ## XRD と例を確認し、パッケージが作れるか確かめる
	@# 例(examples/)が XRD のスキーマに合うか
	$(CROSSPLANE) resource validate apis examples --skip-success-results --crossplane-image $(CROSSPLANE_IMAGE)
	@# テストで使う関数と Provider が、パッケージの依存(apis/crossplane.yaml)のバージョンとそろっているか
	@diff <(awk '/kind: Function/ { f = 1 } /package:/ && f { p = $$2 } /version:/ && p { print p ":" $$2; p = ""; f = 0 }' apis/crossplane.yaml | sort) \
	      <(awk '/package:/ { print $$2 }' test/functions.yaml | sort) \
	  || { echo "NG: test/functions.yaml の関数を、apis/crossplane.yaml の dependsOn とそろえてください" >&2; exit 1; }
	@diff <(awk '/kind: Provider/ { f = 1 } /package:/ && f { p = $$2 } /version:/ && p { print p ":" $$2; p = ""; f = 0 }' apis/crossplane.yaml | sort) \
	      <(awk '/package:/ { print $$2 }' providers/helm/provider.yaml | sort) \
	  || { echo "NG: providers/helm/provider.yaml を、apis/crossplane.yaml の dependsOn とそろえてください" >&2; exit 1; }
	@# パッケージが作れるか(作ったものは捨てる)
	$(CROSSPLANE) xpkg build --package-root=apis --examples-root=examples --package-file=$$(mktemp -d)/check.xpkg

.PHONY: test
test: $(CROSSPLANE) ## Composition を展開し、期待値と比べる(Docker が必要。期待値を作り直すときは UPDATE=1)
	CROSSPLANE=$(CROSSPLANE) CROSSPLANE_VERSION=$(CROSSPLANE_VERSION) bash test/render.sh

.PHONY: build
build: $(CROSSPLANE) ## パッケージを dist/ に作る(バージョンは VERSION)
	mkdir -p $(DIST)
	$(CROSSPLANE) xpkg build --package-root=apis --examples-root=examples --package-file=$(XPKG)

.PHONY: print-version
print-version: ## このコミットのパッケージのバージョンを表示する
	@echo $(VERSION)

.PHONY: push
push: build ## パッケージを OCI レジストリに push する(例: make push REGISTRY=docker.io/<namespace>)
	@test -n "$(REGISTRY)" || { echo "REGISTRY=<push 先> を指定してください" >&2; exit 1; }
	$(CROSSPLANE) xpkg push --package-files=$(XPKG) $(REGISTRY)/$(PACKAGE):$(VERSION)

# 開発中の確認用。パッケージを作らずに、XRD、Composition、関数を KinD のクラスターに直接入れる。
# クラスターでは、普段は training-pfe-platform-gitops がパッケージ(Configuration)を入れる。両方を同時に使わないこと
.PHONY: deploy-local
deploy-local: ## XRD、Composition、関数を KinD のクラスターに直接入れる(Crossplane が入っていること)
	kubectl --context $(CONTEXT) apply -f test/functions.yaml
	kubectl --context $(CONTEXT) wait function --all --for=condition=Healthy --timeout=300s
	kubectl --context $(CONTEXT) apply $(foreach f,$(wildcard apis/*/definition.yaml),-f $(f))
	kubectl --context $(CONTEXT) wait xrd --all --for=condition=Established --timeout=120s
	kubectl --context $(CONTEXT) apply $(foreach f,$(wildcard apis/*/composition-*.yaml),-f $(f))

.PHONY: undeploy-local
undeploy-local: ## deploy-local で入れたものを消す(XR を先に消しておくこと)
	kubectl --context $(CONTEXT) delete --ignore-not-found $(foreach f,$(wildcard apis/*/composition-*.yaml) $(wildcard apis/*/definition.yaml),-f $(f))
	kubectl --context $(CONTEXT) delete --ignore-not-found -f test/functions.yaml

$(CROSSPLANE):
	mkdir -p $(LOCALBIN)
	os=$$(uname -s | tr '[:upper:]' '[:lower:]'); arch=$$(uname -m | sed -e 's/x86_64/amd64/' -e 's/aarch64/arm64/'); \
	  curl -fsSLo $@ "https://cli.crossplane.io/stable/$(CROSSPLANE_VERSION)/bin/$${os}_$${arch}/crossplane"
	chmod +x $@
