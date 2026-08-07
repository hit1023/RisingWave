# RisingWave で MySQL のリアルタイム同期（初心者向けガイド）

ローカルの MySQL（`~/docker/mysql`）の変更を、**リアルタイムに加工しながら別のテーブルへ同期する**構成です。
「そもそも何をしているのか」から、ゼロから自分で作れるところまで、順を追って説明します。

---

## 1. まず、これは何をするもの？

普通のデータベースは「今あるデータに問い合わせる」だけです。
**RisingWave は「流れてくる変更を処理し続けて、結果を常に最新に保つ」** データベースです。

このプロジェクトでやることを一言でいうと：

> MySQL のテーブルが変わったら、それを **自動で** 拾って、**加工・集計** して、**別のテーブルに書き戻す**。
> しかも数秒以内に。バッチ処理も cron も要らない。

図にすると、データはこう流れます：

```
   ①CDCで変更を検知        ②SQLで加工/集計          ③結果を書き戻す
┌──────────────┐        ┌──────────────────┐        ┌──────────────┐
│    MySQL     │        │    RisingWave    │        │    MySQL     │
│  元テーブル   │ ─────▶ │  Source→MV       │ ─────▶ │ 書き戻し先    │
│  (users等)   │ binlog │  (加工・JOIN・集計) │  jdbc  │ (レポート等)  │
└──────────────┘        └──────────────────┘        └──────────────┘
     Source              Materialized View              Sink
    (入口の設定)            (処理の本体)                (出口の設定)
```

この「Source → MV → Sink」の 3 つを SQL で定義するだけ、というのがポイントです。

> 🛠 SQLを手で書くのが不安なら、フォームから生成できる Web ツールが別リポジトリにあります → [bp-hit/rw-tool](https://github.com/bp-hit/rw-tool)

---

## 2. 5分でわかる用語（超重要）

ここだけ読めば全体像がつかめます。難しく考えないでください。

### CDC（Change Data Capture ＝ 変更データキャプチャ）
> **「データベースへの変更を、後から拾う仕組み」**

MySQL は、テーブルへの INSERT / UPDATE / DELETE をすべて **binlog（バイナリログ）** という更新履歴に記録しています（もともとレプリケーション用の機能）。
CDC とは、この binlog を **横から読んで**「今 alice が追加された」「bob が消えた」を検知する技術のこと。

- **ポーリング（定期的に全件SELECTして差分を探す）とは違う**：変更が起きた瞬間だけ、その1件が流れてくる。速くて軽い。
- MySQL 側は普段通り使うだけ。RisingWave が勝手に binlog を読みに来る。

### Source（ソース ＝ 入口）
> **「どこからデータを取り込むか」の接続設定**

「MySQL の `appdb` に、このユーザー・パスワードで、CDC で繋ぐ」という **接続情報のかたまり**。
`CREATE SOURCE` で作ります。**1つのデータベースにつき Source は1つ**でOK（テーブルは後から何個でもぶら下げられる）。

### Table（テーブル ＝ 購読するテーブル）
> **「Source の中の、どのテーブルを取り込むか」**

Source は「接続」なので、その中の具体的なテーブル（`users` とか `orders`）を
`CREATE TABLE ... FROM source名 TABLE 'appdb.users'` で購読します。
RisingWave 側にも同じ名前のテーブルができ、MySQL の中身が丸ごとコピーされ、以後の変更も追従します。

### MV（Materialized View ＝ マテリアライズドビュー ＝ 処理の本体）
> **「結果を保存しておく、自動更新され続けるビュー」**

ここが RisingWave の主役。普通の SQL（`JOIN` / `GROUP BY` / `WHERE` など）で
「取り込んだテーブルをどう加工したいか」を書きます。

- 普通の View は「見るたびに毎回計算」
- **MV は「元データが変わるたびに、結果の方を自動で更新」** → だから見るときは一瞬。常に最新。

例：「users と orders を JOIN してユーザー名付き注文一覧を作る」「ユーザーごとの合計金額を集計する」など。

### Sink（シンク ＝ 出口）
> **「加工結果を、どこへ書き出すか」の設定**

MV の結果を外部（今回は MySQL の別テーブル）へ **書き戻す** 設定。
`CREATE SINK` で作ります。`type=upsert` にすると、元が変わるたびに書き戻し先も
INSERT/UPDATE/DELETE で追従します。

---

### まとめ：3つの役割

| 用語 | 役割 | たとえるなら | 作るコマンド |
|---|---|---|---|
| **Source** | 入口（接続） | 蛇口 | `CREATE SOURCE` |
| **Table** | 購読するテーブル | 蛇口につなぐホース | `CREATE TABLE ... FROM ...` |
| **MV** | 加工・集計の本体 | 浄水器・ミキサー | `CREATE MATERIALIZED VIEW` |
| **Sink** | 出口（書き出し） | 排水口 | `CREATE SINK` |

---

## 3. ゼロから作る手順

「何もない状態から自分で作る」前提で、1つずつやります。

### 🚦 作業する場所の見分け方（重要）

各手順の見出しに、**どこで作業するか**を必ず明記しています。使うコマンドも1対1で対応します。

| バッジ | 作業する場所 | 使うコマンド | SQLの方言 |
|---|---|---|---|
| 🟦 **【MySQL側】** | MySQL に対して実行 | `./my.sh ...` | MySQL |
| 🟩 **【RisingWave側】** | RisingWave に対して実行 | `./rw.sh ...` | PostgreSQL |
| ⬜ **【ホスト側】** | Mac のターミナルで実行 | `docker ...` など | — |

> 迷ったら合言葉：**`./my.sh` を使う手順＝MySQL側**、**`./rw.sh` を使う手順＝RisingWave側**。
> `CREATE SOURCE / TABLE(...FROM...) / MATERIALIZED VIEW / SINK` は必ず 🟩 RisingWave側。
> `CREATE USER / GRANT` と、同期したい元テーブル・書き戻し先テーブルの作成は 🟦 MySQL側。

---

### 手順0 ⬜🟦【ホスト側 → MySQL側】前提の確認

- ⬜【ホスト側】ローカル MySQL が `~/docker/mysql` で起動していること（コンテナ名 `mysql`、ポート 3306）
- 🟦【MySQL側】CDC には MySQL 側で **binlog が ROW 形式**で有効になっている必要があります。確認：
  ```bash
  ./my.sh "SELECT @@log_bin, @@binlog_format, @@binlog_row_image, @@server_id;"
  ```
  期待値：`1 / ROW / FULL / (0以外の数字)`。
  （このプロジェクトの MySQL は最初から条件を満たしているので変更不要でした。もし `binlog_format` が `ROW` でなければ、MySQL の設定で `binlog_format=ROW` にして再起動が必要です。）

### 手順1 ⬜【ホスト側】RisingWave を起動する

Mac のターミナルで docker を操作します。

```bash
cd ~/docker/RisingWave
docker compose up -d          # 起動（初回はイメージ取得で数分）
docker compose ps             # healthy になっていればOK
```

🟩【RisingWave側】起動確認：
```bash
./rw.sh "SELECT version();"   # RisingWave... と返ればOK
```

### 手順2 🟦【MySQL側】CDCユーザ + 元テーブルを作る

> ここは全部 MySQL 側の作業です（`./my.sh` を使います）。

**(2-1) CDC 用ユーザを作る。** RisingWave が binlog を読むための、レプリケーション権限を持つユーザです。

```bash
./my.sh < sql/00_mysql_grant.sql
```
中身（`sql/00_mysql_grant.sql`）：
```sql
CREATE USER IF NOT EXISTS 'rwcdc'@'%' IDENTIFIED BY 'rwcdcpass';
GRANT SELECT, RELOAD, SHOW DATABASES, REPLICATION SLAVE, REPLICATION CLIENT
  ON *.* TO 'rwcdc'@'%';
FLUSH PRIVILEGES;
```
- `REPLICATION SLAVE / CLIENT` … binlog を読むための権限
- `SELECT` … 最初に全件コピー（スナップショット）するため
- `RELOAD` … スナップショット時に一瞬ロックを取るため

**(2-2) 同期したい元テーブルと、書き戻し先テーブルを作る。**

```bash
./my.sh < sql/20_demo_mysql.sql
```
これで `users`（元データ）と `users_enriched`（書き戻し先）ができ、初期データが入ります。
> ポイント：**書き戻し先テーブルは、あとで作る MV の出力列に合わせて、先に用意しておく**必要があります。

### 手順3 🟩【RisingWave側】Source を作る（入口 ＝ MySQLへのCDC接続）

> ここから手順6まではすべて RisingWave 側の作業です（`./rw.sh` で接続）。
> `./rw.sh` で対話シェルに入って貼り付けてもOK、`./rw.sh "..."` で1発実行でもOK。

まず接続設定を1つ作ります。

```sql
CREATE SOURCE mysql_src WITH (
  connector     = 'mysql-cdc',            -- MySQL の CDC で繋ぐ
  hostname      = 'host.docker.internal', -- Dockerコンテナからホストの MySQL を指す名前
  port          = '3306',
  username      = 'rwcdc',                -- 手順2-1で作ったCDCユーザ
  password      = 'rwcdcpass',
  database.name = 'appdb',                -- 対象データベース（キーはクォートしない）
  server.id     = '5001'                  -- MySQLのserver_id(=1)と重複しない任意の数字
);
```
- `host.docker.internal` … 「コンテナの中からホスト（＝あなたのMac）を指す」特別な名前。ホストで公開中の MySQL:3306 に届きます。
- `server.id` … MySQL のレプリカは全員バラバラのIDが必要。MySQL 本体が `1` なので、被らない適当な数字にします。

### 手順4 🟩【RisingWave側】Table を作る（どのテーブルを購読するか）

Source は「接続」なので、その中の `users` テーブルを購読します。

```sql
CREATE TABLE users (
  id         INT,
  name       VARCHAR,
  email      VARCHAR,
  updated_at TIMESTAMPTZ,               -- ★MySQLの timestamp は TIMESTAMPTZ に対応
  PRIMARY KEY (id)
) FROM mysql_src TABLE 'appdb.users';   -- mysql_src の中の appdb.users を購読
```
- 列は MySQL の実テーブルに合わせます。
- **型の対応に注意**：MySQL `timestamp` → RisingWave `TIMESTAMPTZ`。`INT`→`INT`、`varchar`→`VARCHAR` はそのまま。
- 実行すると、MySQL の `users` の中身がまず丸ごとコピーされ（スナップショット）、以後の変更も自動で追従します。

確認：
```sql
SELECT * FROM users;   -- MySQLの中身が見えればOK
```

### 手順5 🟩【RisingWave側】MV を作る（加工の本体）

取り込んだ `users` を加工します。例として `name` を大文字化：

```sql
CREATE MATERIALIZED VIEW users_enriched AS
SELECT
  id,
  UPPER(name) AS name_upper,
  email,
  updated_at
FROM users;
```
- 中身は普通の SQL。`WHERE` で絞る、`JOIN` で結合、`GROUP BY` で集計、なんでもできます。
- この MV は **元の `users` が変わるたびに自動で再計算**されます。

確認：
```sql
SELECT * FROM users_enriched;
```

### 手順6 🟩【RisingWave側】Sink を作る（出口 ＝ MySQLへ書き戻し）

MV の結果を、MySQL の `users_enriched` テーブルへ書き戻します。
（書き戻し **先** は MySQL ですが、この Sink を**定義するのは RisingWave 側**です。書き戻し先テーブル自体は手順2-2で 🟦MySQL側 に作成済み。）

```sql
CREATE SINK users_sink
FROM users_enriched                       -- どのMVを書き出すか
WITH (
  connector   = 'jdbc',                   -- JDBC(汎用DB接続)で書き出す
  jdbc.url    = 'jdbc:mysql://host.docker.internal:3306/appdb?user=app&password=apppass',
  table.name  = 'users_enriched',         -- 書き戻し先テーブル名（手順2-2で作成済み）
  type        = 'upsert',                 -- INSERT/UPDATE/DELETEを追従（重要）
  primary_key = 'id'                      -- upsertの判断に使う主キー
);
```
- `type = 'upsert'` … 同じ主キーが来たら UPDATE、無ければ INSERT、消えたら DELETE。**追従同期にはこれ**。
  （追記専用でよければ `type = 'append-only'` もあります）
- `primary_key` … 書き戻し先テーブルの主キーに合わせます。

> 🟩【RisingWave側】手順3〜6は `sql/10_source_and_sink.sql` にまとまっているので、実際は次の一発でもOK：
> ```bash
> ./rw.sh < sql/10_source_and_sink.sql
> ```

### 手順7 🟦→🟩【MySQL側で変更 → RisingWave側で確認】動作確認（ここが感動ポイント）

**🟦【MySQL側】** 元データを変更してみます：
```bash
./my.sh "UPDATE users SET name='alice_smith' WHERE id=1;"
```
数秒待って、両側を見ると **勝手に更新されています**：
```bash
./my.sh "SELECT * FROM users_enriched;"    # 🟦 MySQL側の書き戻し先（最終結果）
./rw.sh "SELECT * FROM users_enriched;"    # 🟩 RisingWave側のMV（処理の中身）
```

あなたは同期のための操作を一切していません。🟦MySQL側 を1行変えただけ。これが CDC 同期です。

---

## 4. 応用パターン（このリポジトリに入っている実例）

### JOIN：2テーブルを結合してリアルタイムなレポートを作る
1. 🟦【MySQL側】`./my.sh < sql/30_orders_mysql.sql` … `orders`＋書き戻し先を作る
2. 🟩【RisingWave側】`./rw.sh < sql/40_orders_join.sql` … `orders`を購読し `users` と JOIN → Sink

**どちらの元テーブルが変わってもレポートが追従**します。
ポイント：**Source（`mysql_src`）は使い回し**、テーブルだけ追加します。

### 集計：GROUP BY でリアルタイム集計
- 🟩【RisingWave側】`./rw.sh < sql/50_user_order_summary.sql`
「ユーザーごとの注文件数・合計金額」を常に最新に保つ MV。
🟦MySQL側 に注文を1件足すだけで、該当ユーザーの合計が自動で増えます。

---

## 4.5 出力先を DuckDB / Snowflake にする（Parquet 経由）

MySQL 以外へ出したい場合の定番が **「RisingWave が Parquet ファイルを書き出し → 読む側が取り込む」** 方式です。
DuckDB はローカル検証に最適で、将来の **Snowflake 連携と同じ形**（Parquet をオブジェクトストレージ経由で取り込む）になります。

```
[MySQL]→[RisingWave]→ Parquet ┬─(今)  DuckDB が読む（ローカル検証）
                              └─(将来) Snowflake が取り込む（本番）
```

> 📖 **手順は1ステップずつ [docs/parquet-to-duckdb.md](docs/parquet-to-duckdb.md) に詳しく書いています。**
> 共有フォルダの用意 → 両コンテナへのマウント → Parquet Sink 作成 → DuckDB で読む → append-only の扱い → Snowflake への発展、まで。

要点だけ：
- RisingWave(`/out`) と DuckDB(`/parquet`) で **同じホストフォルダ `~/docker/shared/parquet`** を共有する
- Sink は `./rw.sh < sql/60_parquet_sink.sql`、DuckDB 読みは `sql/70_duckdb_read.sql`
- **append-only（追記のみ）**：UPDATE は新しい行の追記、DELETE は反映されない → 最新状態が要るなら重複排除 or 取り込み先で MERGE
- 書き方の癖：パラメータは `fs.path`（`path` ではない）／ `force_append_only='true'` は `ENCODE PARQUET(...)` 側
- 空コミット時の 0 バイト Parquet は掃除する：`find ~/docker/shared/parquet -name '*.parquet' -size 0 -delete`

---

## 5. よくあるハマりどころ

| 症状 | 原因・対処 |
|---|---|
| `sql parser error: expected identifier, found: 'database.name'` | WITH のキーを **クォートしない**（`database.name = 'appdb'` が正）|
| `Incompatible data type ... MySQL type: timestamp, RisingWave type: TIMESTAMP` | MySQL `timestamp` は **`TIMESTAMPTZ`** で受ける |
| Source は作れたが Table でコケる | CDCユーザの権限不足 / `server.id` 重複 / binlog が ROW でない、を確認 |
| 書き戻しが反映されない | Sink の `primary_key` と書き戻し先テーブルのPKが一致しているか、`type=upsert` か確認 |
| コンテナから MySQL に繋がらない | ホスト名は `host.docker.internal`（`localhost`ではない）|

---

## 6. 運用リファレンス

### 起動 / 停止
```bash
cd ~/docker/RisingWave
docker compose up -d      # 起動
docker compose ps         # 状態確認
docker compose down       # 停止（./data は残る＝定義もデータも保持）
```
`./data` を手動削除すると完全初期化されます。

### 接続（便利スクリプト）
```bash
# 🟩 RisingWave側の作業はこれ
./rw.sh                 # RisingWaveの対話SQLシェル（\q で抜ける）
./rw.sh "SELECT 1;"     # 1発だけ実行
./rw.sh < sql/xx.sql    # ファイルを流し込む

# 🟦 MySQL側の作業はこれ
./my.sh                 # MySQL(appdb)の対話SQLシェル（exit で抜ける）
./my.sh "SELECT 1;"     # 1発だけ実行
./my.sh < sql/xx.sql    # ファイルを流し込む
```

### psql の便利コマンド（`./rw.sh` の中で）
| コマンド | 意味 |
|---|---|
| `SHOW SOURCES;` | Source 一覧 |
| `SHOW TABLES;` | Table 一覧 |
| `SHOW MATERIALIZED VIEWS;` | MV 一覧 |
| `SHOW SINKS;` | Sink 一覧 |
| `\d 名前` | 列定義を表示 |
| `\q` | 抜ける |

### ダッシュボード
http://localhost:5691 … Source/MV/Sink の依存関係やスループットが見られます。

### エンドポイント情報
- RisingWave SQL（PostgreSQL互換）: `127.0.0.1:4566`（DB=`dev` / user=`root` / パスワード無し）
- MySQL: `127.0.0.1:3306`（`~/docker/mysql`。root/`rootpass`、アプリ用 `app`/`apppass`）

### 片付け（作った同期を消す）
依存の逆順（Sink → MV → Table → Source）で消します：
```sql
DROP SINK IF EXISTS users_sink;
DROP MATERIALIZED VIEW IF EXISTS users_enriched;
DROP TABLE IF EXISTS users;
DROP SOURCE IF EXISTS mysql_src;
```

---

## 7. ファイル一覧

| ファイル | どこで流す | 実行コマンド | 内容 |
|---|---|---|---|
| `docker-compose.yaml` | ⬜ ホスト | `docker compose up -d` | RisingWave 本体（single_node）|
| `rw.sh` / `my.sh` | ⬜ ホスト | — | RisingWave / MySQL への接続スクリプト |
| `sql/00_mysql_grant.sql` | 🟦 MySQL | `./my.sh < ...` | CDC 用ユーザ `rwcdc` 作成 |
| `sql/20_demo_mysql.sql` | 🟦 MySQL | `./my.sh < ...` | `users` テーブル + 初期データ + 書き戻し先 |
| `sql/30_orders_mysql.sql` | 🟦 MySQL | `./my.sh < ...` | `orders` テーブル + 書き戻し先 |
| `sql/10_source_and_sink.sql` | 🟩 RisingWave | `./rw.sh < ...` | Source / `users`購読 / MV / Sink（基本形）|
| `sql/40_orders_join.sql` | 🟩 RisingWave | `./rw.sh < ...` | `orders`購読 + `users`とJOIN + Sink |
| `sql/50_user_order_summary.sql` | 🟩 RisingWave | `./rw.sh < ...` | ユーザー別 注文集計 MV |
| `sql/60_parquet_sink.sql` | 🟩 RisingWave | `./rw.sh < ...` | MV を Parquet ファイルへ書き出す Sink |
| `sql/70_duckdb_read.sql` | 🟨 DuckDB | `docker exec -it duckdb duckdb` | 書き出した Parquet を DuckDB から読む |

> 🟦 MySQL側 = `./my.sh` ／ 🟩 RisingWave側 = `./rw.sh` ／ ⬜ ホスト = Mac のターミナル ／ 🟨 DuckDB側 = DuckDB CLI/UI。
> ファイル名の番号順ではなく、**上の「どこで流す」でグルーピングして**見ると分かりやすいです。

---

## 8. 対応コネクタ（データソース / 書き出し先）

RisingWave はコネクタ方式で幅広く対応。**★=このプロジェクトで使用済み / ◎=最終目標(Snowflake)**。

### 📥 データソース（入口: `CREATE SOURCE` / CDC）
| 種類 | 主な対応 |
|---|---|
| DBのCDC | **MySQL ★** / PostgreSQL / MongoDB / SQL Server |
| メッセージ・ストリーミング | Kafka / Redpanda / Pulsar / Kinesis / Google Pub/Sub / NATS / MQTT |
| オブジェクトストレージ | S3(互換含む) / GCS / Azure Blob（CSV・JSON・Parquet 等）|
| データレイク | Apache Iceberg |

取り込みフォーマット：JSON / Avro / Protobuf / CSV / Parquet / Bytes、CDC系(Debezium・Maxwell・Canal)。

### 📤 書き出し先（出口: `CREATE SINK`）
| 種類 | 主な対応 |
|---|---|
| RDB(JDBC/ネイティブ) | **MySQL ★** / **PostgreSQL ★** / SQL Server / TiDB / CockroachDB |
| 分析DB・DWH | **Snowflake ◎** / BigQuery / ClickHouse / StarRocks / Doris / Redshift |
| データレイク | Apache Iceberg / Delta Lake |
| オブジェクトストレージ・ファイル | S3 / GCS / Azure Blob / WebHDFS / **ローカルFS ★**（Parquet・JSON）|
| メッセージ・ストリーミング | Kafka / Pulsar / Kinesis / Google Pub/Sub / NATS / MQTT |
| 検索・KVS・その他 | Elasticsearch / OpenSearch / Redis / Cassandra / MongoDB / DynamoDB |

**入口/出口の向きに注意**（同じ製品でも両対応とは限らない）：
- **Redis は出口(Sink)専用**。MVの最新結果をKV(キー=primary_key / 値=JSON等)で書き出し、アプリから高速参照する“サービング/キャッシュ層”向け。**Sourceには使えない**。
- **Kafka / S3 / Iceberg などは入口・出口の両方**に使える。

> ⚠️ 対応コネクタは **RisingWave のバージョンで増減**します（本環境は `3.0.2`）。
> 実際に使う前に、そのバージョンの公式ドキュメントで対応可否と `WITH (...)` の項目を確認してください。
> 補足：**Kafka 等のメッセージ基盤は必須ではありません**。本プロジェクトは `mysql-cdc` で直結しており Kafka は未使用です。

---

## 補足：RisingWave が向いている／向いていないケース

- **向いている**：取り込み途中でリアルタイムに **加工・JOIN・集計** したい。複数ソースを1つにまとめたい。
- **オーバースペックかも**：単純な「MySQL → MySQL の丸ごとコピー」だけなら、MySQL ネイティブのレプリケーションや Debezium 単体の方が軽いことも。
