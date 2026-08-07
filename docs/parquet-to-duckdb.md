# Parquet 出力 → DuckDB 取り込み 詳細ガイド

RisingWave の加工結果を **Parquet ファイル**として書き出し、**DuckDB**で読むまでの手順を、ゼロから1つずつ説明します。
将来 Snowflake に載せ替えるときも同じ考え方（Parquet をストレージ経由で取り込む）なので、その予行演習になります。

> 関連: 全体像・用語（CDC / Source / MV / Sink）は [../README.md](../README.md) を参照。

---

## 0. まず認識合わせ：RisingWave の役割

「RisingWave＝Parquetを吐くだけ」ではありません。Parquet 出力は**出口（Sink）の一形態**です。

```
① CDC取り込み        ② ストリーム処理（主役）          ③ 出力（差し替え可能）
MySQLのbinlogを  →  JOIN/集計/フィルタを変更のたびに  →  Parquet / MySQL /
リアルタイム購読       増分再計算し、結果を常に最新に保つ    Snowflake / Kafka ...
```

- 価値の中心は **②のリアルタイム加工**（`CREATE MATERIALIZED VIEW`）。
- このガイドでは、その結果を出口③として **Parquet ファイル**に出す。
- 「ただの変換」なら RisingWave は不要。RisingWave を使う意味は②にある。

---

## 1. このガイドの到達点

```
[MySQL]──CDC──▶[RisingWave]──Parquet──▶ 共有フォルダ ──読む──▶[DuckDB]
  元データ        MV=加工/JOIN/集計       (ホスト上の実体)        分析・検証
```

- RisingWave コンテナと DuckDB コンテナが **同じホストフォルダ**を共有する。
- RisingWave がそこへ Parquet を書き、DuckDB がそれを読む。

---

## 2. 前提

- RisingWave が起動している（`cd ~/docker/RisingWave && docker compose up -d`）。
- MySQL(`~/docker/mysql`) が起動し、CDC パイプラインが作成済み。
  - 少なくとも `orders_report`（JOIN の MV）が存在すること。未作成なら：
    ```bash
    cd ~/docker/RisingWave
    ./my.sh < sql/20_demo_mysql.sql
    ./my.sh < sql/30_orders_mysql.sql
    ./rw.sh < sql/10_source_and_sink.sql
    ./rw.sh < sql/40_orders_join.sql
    ```
- DuckDB コンテナ(`~/docker/duckdb-docker`) が起動している。

---

## 3. 手順

### Step 1 — 共有フォルダを作る
RisingWave と DuckDB の両方から見えるホスト上のフォルダを用意する。

```bash
mkdir -p ~/docker/shared/parquet
```

### Step 2 — RisingWave にフォルダをマウントして再起動
`~/docker/RisingWave/docker-compose.yaml` の `volumes:` に次の1行を追加する（済んでいれば飛ばす）。

```yaml
    volumes:
      - ./data:/root/.risingwave
      - ~/docker/shared/parquet:/out      # ← これを追加。コンテナ内では /out として見える
```

反映：
```bash
cd ~/docker/RisingWave
docker compose up -d          # コンテナを作り直す（./data のため定義・データは保持される）
docker compose ps             # healthy を確認
```

### Step 3 — Parquet Sink を作る
`orders_report` の結果を `/out/orders_report` 以下に Parquet で書き出す Sink を作る。

```bash
./rw.sh < sql/60_parquet_sink.sql
```

中身と各オプションの意味：
```sql
CREATE SINK orders_parquet_sink AS
SELECT * FROM orders_report                    -- どの MV を出すか
WITH (
  connector = 'fs',                            -- ローカルファイルシステムへ書き出す
  fs.path   = '/out/orders_report',            -- ★パラメータ名は path ではなく fs.path
  type      = 'append-only'                    -- 追記のみ（ファイル出力の基本）
) FORMAT PLAIN ENCODE PARQUET (                 -- 出力フォーマットは Parquet
  force_append_only = 'true'                   -- ★これは WITH ではなく ENCODE 側に書く
);
```

**ハマりどころ（実際に踏んだエラー）**
| エラー | 対処 |
|---|---|
| `missing field 'fs.path'` | `path=` ではなく `fs.path=` にする |
| `The sink of retract stream cannot be append-only ...` | `force_append_only='true'` を **`ENCODE PARQUET(...)` の中**に書く |

> retract stream = 更新・削除が起きうる MV のこと。`force_append_only='true'` を付けると、
> **DELETE は捨てられ、UPDATE は INSERT に変換**される（＝追記ログになる）。

作成できたか確認：
```bash
./rw.sh "SHOW SINKS;"
```

### Step 4 — ファイルが出たか確認（＆空ファイル掃除）
数秒待つと Parquet が書き出される。

```bash
find ~/docker/shared/parquet -type f -name '*.parquet' -exec ls -la {} \;
```

RisingWave は**空コミット時に 0 バイトの Parquet を作る**ことがある。これがあると DuckDB の読み込みが
`too small to be a Parquet file` で失敗するので、掃除する：

```bash
find ~/docker/shared/parquet -name '*.parquet' -size 0 -delete
```

### Step 5 — DuckDB に同じフォルダをマウントして再起動
`~/docker/duckdb-docker/docker-compose.yml` の `volumes:` に次を追加する（済んでいれば飛ばす）。

```yaml
    volumes:
      - ./data:/db
      - ./data/notebooks:/root/.duckdb/extension_data/ui
      - ~/snowflake-learning:/data-src:ro
      - ~/docker/shared/parquet:/parquet:ro    # ← 追加。読み取り専用でOK
```

反映：
```bash
cd ~/docker/duckdb-docker
docker compose up -d
docker exec duckdb ls /parquet/orders_report   # ファイルが見えればOK
```

### Step 6 — DuckDB で読む
DuckDB CLI に入る（または UI: http://localhost:4213 ）：
```bash
docker exec -it duckdb duckdb /db/mydb.duckdb
```

**(6-1) 全件そのまま読む**（append-only なので、更新後は同じキーが複数行出る点に注意）
```sql
SELECT order_id, user_name, amount, status
FROM read_parquet('/parquet/orders_report/*.parquet', union_by_name = true)
ORDER BY order_id;
```

**(6-2) 毎回書くのが面倒ならビューにする**（ファイルが増えても自動反映）
```sql
CREATE OR REPLACE VIEW orders_report AS
SELECT * FROM read_parquet('/parquet/orders_report/*.parquet', union_by_name = true);

SELECT * FROM orders_report;   -- 以後はこれだけ
```

### Step 7 — リアルタイム性を体験する
別ターミナルで MySQL を変更 → 数秒後に新しい Parquet が増える → DuckDB のビューにも反映される。

```bash
# 1) MySQL 側で注文を追加
cd ~/docker/RisingWave
./my.sh "INSERT INTO orders (id, user_id, amount, status) VALUES (200, 2, 4200, 'paid');"

# 2) 少し待って空ファイル掃除
sleep 10 && find ~/docker/shared/parquet -name '*.parquet' -size 0 -delete

# 3) DuckDB 側で再度 SELECT すると 200 が増えている
docker exec -i duckdb duckdb -c "SELECT * FROM read_parquet('/parquet/orders_report/*.parquet', union_by_name=true) WHERE order_id=200;"
```

---

## 4. append-only（追記のみ）を正しく扱う

ファイル Sink は**上書きしない**。UPDATE は「新しい行の追記」になるため、同じ主キーの行が複数たまる。
「最新状態」を得る代表的な方法：

### 方法A：読む側で重複排除する
更新時刻などの並べ替えキーで、キーごとに最新1行だけ選ぶ。
```sql
-- 例: filename の新しさで近似（実運用は MV に更新時刻列を持たせるのが確実）
SELECT * EXCLUDE (rn) FROM (
  SELECT *, row_number() OVER (PARTITION BY order_id ORDER BY filename DESC) AS rn
  FROM read_parquet('/parquet/orders_report/*.parquet', union_by_name = true, filename = true)
) WHERE rn = 1;
```
> より確実にするには、MV 側に更新時刻の列を持たせる：
> ```sql
> CREATE MATERIALIZED VIEW orders_report AS
> SELECT o.id AS order_id, u.name AS user_name, ..., proctime() AS _ts
> FROM orders o JOIN users u ON o.user_id = u.id;
> ```
> そして `ORDER BY _ts DESC` で最新を選ぶ。

### 方法B：取り込み先で MERGE する（Snowflake 向き）
Snowflake なら、ステージした Parquet を主キーで `MERGE INTO` して最新状態のテーブルに畳み込む。
これが本番での定石。

---

## 5. 将来：Snowflake への載せ替え

考え方は同じ（Parquet をストレージ経由で取り込む）。RisingWave には**ネイティブ `snowflake` Sink** があり、
内部で S3 に Parquet をステージして Snowflake へロードする。Sink をこう差し替えるイメージ：

```sql
CREATE SINK orders_snowflake_sink AS
SELECT * FROM orders_report
WITH (
  connector = 'snowflake',
  s3.bucket_name = '<your-bucket>',
  s3.path        = 'orders_report/',
  s3.credentials.access = '<AWS_ACCESS_KEY_ID>',
  s3.credentials.secret = '<AWS_SECRET_ACCESS_KEY>',
  s3.region_name = 'ap-northeast-1',
  snowflake.database = '<DB>',
  snowflake.schema   = '<SCHEMA>',
  snowflake.pipe     = '<SNOWPIPE>',
  -- ... Snowflake 側の認証（RSA キーペア等） ...
) FORMAT PLAIN ENCODE PARQUET (force_append_only = 'true');
```
- まず S3（本物 or MinIO）を用意する必要がある。
- Snowflake 側では Snowpipe / 外部ステージ / MERGE の設計が要る。
- **ローカルの本ガイド（fs + DuckDB）で「Parquet の中身が正しい」ことを検証してから**移ると安全。

---

## 6. トラブルシュート

| 症状 | 原因・対処 |
|---|---|
| `too small to be a Parquet file` | 0バイトのファイル。`find ... -size 0 -delete` で掃除 |
| `missing field 'fs.path'` | `path=` を `fs.path=` に |
| `retract stream cannot be append-only` | `force_append_only='true'` を `ENCODE PARQUET(...)` の中に |
| DuckDB に `/parquet` が無い | duckdb-docker の compose にマウント追加＆ `up -d` で作り直したか |
| ファイルが増えない | Sink が作れているか（`SHOW SINKS;`）、MV に変更が流れているか確認 |
| 同じ主キーが複数行 | 仕様（append-only）。第4章の重複排除で対処 |

---

## 7. 後片付け

Parquet Sink だけ止める：
```bash
./rw.sh "DROP SINK orders_parquet_sink;"
```
書き出したファイルを消す：
```bash
rm -rf ~/docker/shared/parquet/orders_report
```
