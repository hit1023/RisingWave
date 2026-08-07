-- DuckDB 側で実行（RisingWave ではない）。
-- RisingWave が /out に書き出した Parquet を DuckDB から読む。
--
-- 実行例:
--   docker exec -it duckdb duckdb /db/mydb.duckdb   # コンテナ内の DuckDB CLI
--   （または http://localhost:4213 の DuckDB UI）
--
-- 前提: duckdb-docker/docker-compose.yml で
--       ~/docker/shared/parquet:/parquet:ro をマウント済み。

-- 1) 素直に全ファイルを読む（append-only なので更新後は重複行が出る点に注意）
SELECT order_id, user_name, amount, status
FROM read_parquet('/parquet/orders_report/*.parquet', union_by_name = true)
ORDER BY order_id;

-- 2) 「最新状態」だけ取り出す例（重複排除）
--    ※ ここでは Parquet の行が挿入された順の目安として filename/行番号を使う簡易版。
--    実運用では MV 側に更新時刻の列（例: proctime）を持たせて、それで最新を選ぶのが確実。
SELECT order_id, user_name, amount, status
FROM (
  SELECT *,
         row_number() OVER (PARTITION BY order_id
                            ORDER BY filename DESC) AS rn
  FROM read_parquet('/parquet/orders_report/*.parquet',
                    union_by_name = true, filename = true)
)
WHERE rn = 1
ORDER BY order_id;

-- 3) 毎回読むのが面倒なら DuckDB 側にビューを作る（ファイルが増えても自動で反映）
CREATE OR REPLACE VIEW orders_report AS
SELECT * FROM read_parquet('/parquet/orders_report/*.parquet', union_by_name = true);
-- 以後は  SELECT * FROM orders_report;  でOK
