-- RisingWave 側で実行。MV の結果を Parquet ファイルとして共有フォルダへ書き出す。
--   ./rw.sh < sql/60_parquet_sink.sql
--
-- 前提:
--   - docker-compose.yaml で ~/docker/shared/parquet:/out をマウント済み
--   - orders_report MV が存在する（sql/40_orders_join.sql 実行済み）
--
-- 注意（重要）: ファイル Sink は append-only（追記のみ）。
--   元データを UPDATE すると「上書き」ではなく「新しい行が追記」される。
--   DELETE は捨てられ、UPDATE は INSERT に変換される。
--   → 「最新状態」が欲しい場合は、読む側で重複排除するか、取り込み先で MERGE する。
--
-- ★書き方の要点（ハマりどころ）:
--   - パラメータ名は path ではなく fs.path
--   - force_append_only は WITH ではなく ENCODE PARQUET(...) 側に書く

CREATE SINK orders_parquet_sink AS
SELECT * FROM orders_report
WITH (
  connector = 'fs',                 -- ローカルファイルシステムへ書き出す
  fs.path   = '/out/orders_report',  -- コンテナ内パス（ホストの ~/docker/shared/parquet に対応）
  type      = 'append-only'
) FORMAT PLAIN ENCODE PARQUET (force_append_only = 'true');

-- 参考: 将来 Snowflake に直接送る場合は、同じ発想で connector を snowflake に変える。
-- RisingWave は内部で S3 にParquetをステージして Snowflake へロードする。
-- CREATE SINK ... WITH (
--   connector = 'snowflake',
--   s3.bucket_name = '...', s3.path = '...',
--   snowflake.database = '...', snowflake.schema = '...', snowflake.pipe = '...',
--   ... 認証情報 ...
-- );
