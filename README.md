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
接続には同梱スクリプト `./rw.sh`（RisingWave用）と `./my.sh`（MySQL用）を使います。

### 手順0：前提の確認

- ローカル MySQL が `~/docker/mysql` で起動していること（コンテナ名 `mysql`、ポート 3306）
- CDC には MySQL 側で **binlog が ROW 形式**で有効になっている必要があります。確認：
  ```bash
  ./my.sh "SELECT @@log_bin, @@binlog_format, @@binlog_row_image, @@server_id;"
  ```
  期待値：`1 / ROW / FULL / (0以外の数字)`。
  （このプロジェクトの MySQL は最初から条件を満たしているので変更不要でした。もし `binlog_format` が `ROW` でなければ、MySQL の設定で `binlog_format=ROW` にして再起動が必要です。）

### 手順1：RisingWave を起動する

```bash
cd ~/docker/RisingWave
docker compose up -d          # 起動（初回はイメージ取得で数分）
docker compose ps             # healthy になっていればOK
```

起動確認：
```bash
./rw.sh "SELECT version();"   # RisingWave... と返ればOK
```

### 手順2：MySQL 側の準備（CDCユーザ + 元テーブル）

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

### 手順3：Source を作る（入口 ＝ MySQLへのCDC接続）

ここから RisingWave 側（`./rw.sh` で接続）。まず接続設定を1つ作ります。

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

### 手順4：Table を作る（どのテーブルを購読するか）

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

### 手順5：MV を作る（加工の本体）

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

### 手順6：Sink を作る（出口 ＝ MySQLへ書き戻し）

MV の結果を、MySQL の `users_enriched` テーブルへ書き戻します。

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

> 手順3〜6は `sql/10_source_and_sink.sql` にまとまっているので、実際は次の一発でもOK：
> ```bash
> ./rw.sh < sql/10_source_and_sink.sql
> ```

### 手順7：動作確認（ここが感動ポイント）

MySQL 側を変更してみます（別ターミナル、または `./my.sh`）：
```bash
./my.sh "UPDATE users SET name='alice_smith' WHERE id=1;"
```
数秒待って、書き戻し先を見ると **勝手に更新されています**：
```bash
./my.sh "SELECT * FROM users_enriched;"       # MySQL側の最終結果
./rw.sh "SELECT * FROM users_enriched;"        # RisingWave側のMV
```

あなたは同期のための操作を一切していません。MySQL を1行変えただけ。これが CDC 同期です。

---

## 4. 応用パターン（このリポジトリに入っている実例）

### JOIN：2テーブルを結合してリアルタイムなレポートを作る
`sql/30_orders_mysql.sql`（MySQL）＋ `sql/40_orders_join.sql`（RisingWave）。
`orders` を追加購読し、`users` と JOIN。**どちらの元テーブルが変わってもレポートが追従**します。
ポイント：**Source（`mysql_src`）は使い回し**、テーブルだけ追加します。

### 集計：GROUP BY でリアルタイム集計
`sql/50_user_order_summary.sql`（RisingWave）。
「ユーザーごとの注文件数・合計金額」を常に最新に保つ MV。
MySQL に注文を1件足すだけで、該当ユーザーの合計が自動で増えます。

---

## 4.5 出力先を DuckDB / Snowflake にする（Parquet 経由）

MySQL 以外へ出したい場合の定番が **「RisingWave が Parquet ファイルを書き出し → 読む側が取り込む」** 方式です。
DuckDB はローカル検証に最適で、将来の **Snowflake 連携と同じ形**（Parquet をオブジェクトストレージ経由で取り込む）になります。

```
[MySQL]→[RisingWave]→ Parquet ┬─(今)  DuckDB が読む（ローカル検証）
                              └─(将来) Snowflake が取り込む（本番）
```

### やり方（このリポジトリでの実装）
1. RisingWave コンテナと DuckDB コンテナで **同じホストフォルダ**を共有する
   - RisingWave: `docker-compose.yaml` に `~/docker/shared/parquet:/out`
   - DuckDB: `duckdb-docker/docker-compose.yml` に `~/docker/shared/parquet:/parquet:ro`
   - 変更後は両コンテナを `docker compose up -d` で作り直す
2. RisingWave 側で Parquet Sink 作成：`./rw.sh < sql/60_parquet_sink.sql`
3. DuckDB 側で読む：`sql/70_duckdb_read.sql`（`docker exec -it duckdb duckdb` か UI http://localhost:4213 ）

### ★重要：append-only（追記のみ）の注意
ファイル Sink は **上書きしません**。元データを UPDATE すると新しい行が追記され、DELETE は反映されません。
- 「変更ログ／イベントの蓄積」には最適
- 「最新状態」が欲しいときは、**読む側で重複排除**（`sql/70_duckdb_read.sql` の例2）するか、**取り込み先で MERGE**（Snowflake の得意技）する

### ★書き方のハマりどころ（ファイル Sink 特有）
- パラメータ名は `path` ではなく **`fs.path`**
- `force_append_only` は WITH ではなく **`ENCODE PARQUET(...)` 側**に書く
- retract stream（更新・削除がある MV）を append-only で出すには `force_append_only='true'` が必須

### 将来の Snowflake 直結
RisingWave には **ネイティブの `snowflake` Sink** があり、内部で S3 に Parquet をステージして Snowflake へロードします。
今のローカル Parquet 方式はその予行演習。移行時は Sink の `connector` を `snowflake` に変え、S3・認証情報を足すだけ（雛形は `sql/60_parquet_sink.sql` 末尾のコメント参照）。

### 0バイトファイルについて
RisingWave は空コミット時に 0 バイトの Parquet を作ることがあり、そのままだと DuckDB の読み込みが失敗します。掃除：
```bash
find ~/docker/shared/parquet -name '*.parquet' -size 0 -delete
```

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
./rw.sh                 # RisingWaveの対話SQLシェル（\q で抜ける）
./rw.sh "SELECT 1;"     # 1発だけ実行
./rw.sh < sql/xx.sql    # ファイルを流し込む

./my.sh                 # MySQL(appdb)の対話SQLシェル（exit で抜ける）
./my.sh "SELECT 1;"     # 1発だけ実行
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

| ファイル | 流す先 | 内容 |
|---|---|---|
| `docker-compose.yaml` | — | RisingWave 本体（single_node）|
| `rw.sh` / `my.sh` | — | RisingWave / MySQL への接続スクリプト |
| `sql/00_mysql_grant.sql` | MySQL | CDC 用ユーザ `rwcdc` 作成 |
| `sql/20_demo_mysql.sql` | MySQL | `users` テーブル + 初期データ + 書き戻し先 |
| `sql/10_source_and_sink.sql` | RisingWave | Source / `users`購読 / MV / Sink（基本形）|
| `sql/30_orders_mysql.sql` | MySQL | `orders` テーブル + 書き戻し先 |
| `sql/40_orders_join.sql` | RisingWave | `orders`購読 + `users`とJOIN + Sink |
| `sql/50_user_order_summary.sql` | RisingWave | ユーザー別 注文集計 MV |
| `sql/60_parquet_sink.sql` | RisingWave | MV を Parquet ファイルへ書き出す Sink |
| `sql/70_duckdb_read.sql` | DuckDB | 書き出した Parquet を DuckDB から読む |

---

## 補足：RisingWave が向いている／向いていないケース

- **向いている**：取り込み途中でリアルタイムに **加工・JOIN・集計** したい。複数ソースを1つにまとめたい。
- **オーバースペックかも**：単純な「MySQL → MySQL の丸ごとコピー」だけなら、MySQL ネイティブのレプリケーションや Debezium 単体の方が軽いことも。
