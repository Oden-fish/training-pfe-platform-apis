# training-pfe-platform-apis

プラットフォーム API: Crossplane の XRD / Composition / Function

アプリチームが「データベースがほしい」「Kafka のトピックがほしい」「自分用の開発環境がほしい」と宣言するための API です。プラットフォームチームが作り、Crossplane の Configuration パッケージとして OCI レジストリに push します。クラスターには `training-pfe-platform-gitops` が入れます(バージョンもそこで決めます)。

## API

グループは `platform.example.com`、バージョンは `v1alpha1` です。どれも名前空間の中に作る XR(composite resource)です。

| 種類 | 短縮名 | アプリチームが書くもの | 返す接続情報(`status.connection`) | 作るもの(Composition `*-local`) |
|---|---|---|---|---|
| `Database` | `db` | `size`(small / medium)、`databaseName` | `secretName`(キー `host`、`port`、`dbname`、`username`、`password` など)、`host`、`port` | CloudNativePG の `Cluster` |
| `KeyValueStore` | `kvs` | `size` | `url`(`redis://<ホスト>:6379`) | Valkey の `Deployment` と `Service` |
| `MessageBroker` | `mb` | `size`、`topics`(名前とパーティションの数) | `bootstrapServers` | Strimzi の `Kafka`、`KafkaNodePool`、`KafkaTopic`、ambient 用の `NetworkPolicy` |
| `Environment` | `env` | `app.enabled`(アプリを入れるか)、`app.chartVersion`、`app.tags`(サービスごとのイメージのタグ) | `vcluster`、`connectCommand`、`url` | vCluster、上の 3 つの XR、vCluster の中のアプリ(Composition `environments-vcluster`。下の「開発環境」) |

例は [`examples/`](examples/) にあります。

```bash
kubectl apply -n team-a -f examples/database.yaml
kubectl get db -n team-a          # READY が True になるまで待つ
kubectl explain database.spec     # 項目の説明
```

`Composition` は「どこにどう作るか」を表します。勉強会で使うのは、同じクラスターに作る `*-local`(ラベル `provider: local`)です。XR の `spec.crossplane.compositionSelector` を書かなければ、これが使われます(XRD の `defaultCompositionRef`)。

### クラウドの Composition(コード例)

`Database` には、クラウドの DB で作る Composition もあります。勉強会の KinD では動かさず、「同じ API のまま、作り方だけを差し替えられる」ことを示すコード例です。

| Composition | ラベル | 作るもの | Provider |
|---|---|---|---|
| `databases-local` | `provider: local` | CloudNativePG の `Cluster` | なし(Crossplane v2 が直接作る) |
| `databases-aws` | `provider: aws` | RDS for PostgreSQL の `Instance` | [provider-aws-rds](providers/aws/provider.yaml) |
| `databases-gcp` | `provider: gcp` | Cloud SQL の `DatabaseInstance`、`Database`、`User` | [provider-gcp-sql](providers/gcp/provider.yaml) |

アプリチームは、XR に `compositionSelector` を 1 行足すだけで切り替えます。アプリへの約束(Secret `<名前>-app` の `host`、`port`、`dbname`、`username`、`password` と、`status.connection`)はどれも同じなので、アプリの chart は変えずに済みます。

```yaml
spec:
  size: small
  databaseName: loan
  crossplane:
    compositionSelector:
      matchLabels:
        provider: aws
```

クラウドで使うには、プラットフォームチームが次を用意します。

1. Provider と、認証情報の `ClusterProviderConfig`(`providers/aws/`、`providers/gcp/`)。
2. ネットワーク(VPC、DB のサブネットグループとセキュリティグループ、Cloud SQL のプライベート接続)。
3. `EnvironmentConfig` `platform-settings` に、アカウントやプロジェクトごとの値を書く(`training-pfe-platform-gitops` の `bootstrap/values.yaml` の `platformSettings` から作る)。Composition はパッケージとして公開するので、アカウントの値を書かずに、クラスターの設定から読みます。

```yaml
platformSettings:
  aws:
    region: ap-northeast-1
    dbSubnetGroupName: platform-db              # DB を置くサブネットグループ
    vpcSecurityGroupIds: [sg-0123456789abcdef0]
  gcp:
    project: example-project
    region: asia-northeast1
    network: projects/example-project/global/networks/platform
```

Provider は、このパッケージの依存(`apis/crossplane.yaml` の `dependsOn`)に入れていません。入れると、勉強会の KinD にもクラウドの Provider が入ってしまうためです。クラウドで使うクラスターでは、Provider を別に入れてください。

`KeyValueStore`(ElastiCache / Memorystore)と `MessageBroker`(Amazon MSK / Pub/Sub など)のクラウドの Composition は、同じ形で足せます。

### 開発環境(`Environment`)

`Environment` は、アプリチームが自分用の開発環境を作るための API です(Ch6)。1 つ作ると、Composition `environments-vcluster` が次を作ります。

1. vCluster(同じ名前空間に、仮想の Kubernetes クラスター)。provider-helm の `Release` で vCluster の chart を入れる。
2. `app.enabled: true` のとき、データベース、キャッシュ、Kafka(`Database`、`KeyValueStore`、`MessageBroker`)をホスト側に作る。vCluster の中に作ると重いため、ホスト側のものを vCluster に見せる(Secret とサービスを vCluster に同期する)。
3. それらの準備ができたら、vCluster の中に与信審査アプリの chart を入れる(`app.chartVersion`、`app.tags` でバージョンを選ぶ)。
4. 共有の Gateway に `HTTPRoute` を作り、`http://<名前空間>.<ingressDomain>:<ingressPort>/` で画面を開けるようにする(`status.url`)。

```bash
kubectl create namespace env-alice
kubectl apply -n env-alice -f examples/environment.yaml
kubectl get env -n env-alice                   # READY が True になるまで待つ(数分)
vcluster connect example-env -n env-alice      # vCluster の中に入る(status.connectCommand)
```

- **1 つの名前空間に、`Environment` は 1 つだけ**作れます(vCluster が 1 つの名前空間に 1 つしか置けないため)。環境ごとに名前空間を作ってください。
- 消すときは、先に `Environment` を消し、中のリソース(`kubectl get releases.helm.m.crossplane.io,mb -n <名前空間>`)が消えてから名前空間を消します。名前空間ごと消すと `KafkaTopic` が残って止まります(上の `MessageBroker` の説明)。
- `app.enabled` は、作った後に変えられません。
- 使うには、provider-helm(`apis/crossplane.yaml` の `dependsOn` に入れている)と、その `ClusterProviderConfig` `in-cluster`、`EnvironmentConfig` `platform-settings` の `environment`(イメージのレジストリ、アプリの chart の既定のバージョン、Gateway、ホスト名)が要ります。どれも `training-pfe-platform-gitops` が入れます。

## 構成

```
apis/                       パッケージの中身(make build でまとめる)
├── crossplane.yaml         パッケージの情報と、依存する関数(function-go-templating、function-auto-ready)と Provider(provider-helm)
├── database/               XRD(definition.yaml)と Composition(composition-<どこに作るか>.yaml。local、aws、gcp)
├── keyvaluestore/
├── messagebroker/
└── environment/            開発環境(Composition は vcluster)
examples/                   アプリチームが書く XR の例(パッケージにも入る)
providers/<aws|gcp>/        クラウドの Composition が使う Provider と ClusterProviderConfig(パッケージには入らない)
providers/helm/             Environment が使う provider-helm(make test のスキーマの確認用。入れるのは dependsOn と platform-gitops)
test/
├── functions.yaml          make test で使う関数(apis/crossplane.yaml とバージョンをそろえる)
├── extra-resources.yaml    make test で Composition に渡す、クラスターの設定(EnvironmentConfig platform-settings)
├── render.sh
└── cases/<API>-<Composition>-<内容>/
    ├── xr.yaml             入力の XR
    ├── observed.yaml       (任意)クラスターにすでにあるリソースの状態
    └── expected.yaml       期待する結果
```

Composition は、関数のパイプラインで書きます。

1. `function-go-templating`: Helm と同じ Go のテンプレートで、作るリソースと XR の `status` を書く。
2. `function-auto-ready`: 作ったリソースの準備ができたら、XR を `Ready` にする。

XR を消すと、Crossplane は作ったリソースをまとめて消します。消す順序が要るときは、Crossplane の `Usage`(`protection.crossplane.io/v1beta1`)を一緒に作ります。`MessageBroker` では、`KafkaTopic` → `Kafka` → `KafkaNodePool` と `NetworkPolicy` の順に消します。`KafkaTopic` には Strimzi の finalizer が付き、Topic Operator がブローカーからトピックを消してから外すためです。

- finalizer は無効にしません。Strimzi 1.3.1 では、無効にすると、同じ名前空間の別の Kafka の `KafkaTopic` を消したときに、同じ名前のトピックまで消してしまいます([strimzi/strimzi-kafka-operator#13309](https://github.com/strimzi/strimzi-kafka-operator/issues/13309))。chart から XR に切り替えるとき(同じ名前空間に Kafka が 2 つある)に起きます。
- 名前空間ごと消すと、Topic Operator も同時に消えるので、`KafkaTopic` が残って止まります。先に XR を消してください。止まったときは、`KafkaTopic` の finalizer を手で外します。

## 開発

Dev Container(`.devcontainer/`)の中で実行します。Crossplane の CLI は `make` が `bin/` に入れます。

```bash
make lint            # 例が XRD に合うか、関数のバージョンがそろっているか、パッケージが作れるか
make test            # Composition を展開し(crossplane composition render)、期待値と比べる。Docker が必要。
                     # クラウドの Composition は、Provider のスキーマでも確かめる(初回は Provider のパッケージをダウンロードする)
make test UPDATE=1   # 期待値を作り直す。差分は git diff で確認してからコミットする
make test RENDER_TIMEOUT=5m   # 1 ケースの制限時間(既定 3m)を延ばす
make build           # dist/ にパッケージを作る
```

`make test` は、最初に Crossplane 本体と関数のイメージを pull します(失敗したら 3 回まで試す)。

KinD のクラスターで試すときは、パッケージを作らずに直接入れられます(Crossplane、CloudNativePG、Strimzi が入っていること。`Environment` には、`training-pfe-platform-gitops` が入れる provider-helm と `platform-settings` も要る)。

```bash
make deploy-local    # XRD、Composition、関数を直接入れる
make undeploy-local
```

Crossplane が Composition のリソース(CloudNativePG や Strimzi のリソースなど)を作るには、その権限が要ります。権限(ClusterRole)はパッケージに入れられないので、`training-pfe-platform-gitops` が入れます。Composition で新しい種類のリソースを使うときは、そちらにも足してください。

## リリース

| きっかけ | CI でやること | パッケージのバージョン |
|---|---|---|
| PR | `make lint test` | push しない |
| `main` へのマージ | パッケージを push | `v0.0.0-sha-<短い SHA>` |
| タグ `vX.Y.Z` | パッケージを push | `vX.Y.Z` |

クラスターに入れるバージョンは、`training-pfe-platform-gitops` の `bootstrap/values.yaml`(`platformApis.version`)を書き換える PR で決めます。XRD の項目を消したり、意味を変えたりするときは、使っている環境を確かめてから出します(XR が XRD に合わなくなるため)。
