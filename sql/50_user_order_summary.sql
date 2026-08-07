-- RisingWave 側で実行。ユーザーごとの注文件数・合計金額をリアルタイム集計する MV。
--   ./rw.sh < sql/50_user_order_summary.sql
--
-- 前提: sql/10_source_and_sink.sql と sql/40_orders_join.sql 実行済み
--       （users と orders が購読済みであること）。

CREATE MATERIALIZED VIEW user_order_summary AS
SELECT
  u.id           AS user_id,
  u.name         AS user_name,
  COUNT(o.id)    AS order_count,   -- 注文件数
  SUM(o.amount)  AS total_amount   -- 合計金額
FROM users u
LEFT JOIN orders o ON o.user_id = u.id   -- LEFT JOIN: 注文ゼロのユーザーも件数0で残す
GROUP BY u.id, u.name;

-- 確認:
--   SELECT * FROM user_order_summary ORDER BY user_id;
--
-- MySQL 側で注文を足すと、該当ユーザーの行が自動更新される:
--   ./my.sh "INSERT INTO orders (id, user_id, amount, status) VALUES (103, 1, 5000, 'paid');"
