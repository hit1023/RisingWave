-- RisingWave 側で実行。既存の mysql_src / users を使い回し、
-- orders を追加して users と JOIN したレポートを MySQL へ書き戻す。
--   docker run --rm -i --add-host host.docker.internal:host-gateway postgres:16-alpine \
--     psql -h host.docker.internal -p 4566 -d dev -U root < sql/40_orders_join.sql
--
-- 前提: sql/10_source_and_sink.sql 実行済み（mysql_src と users が存在すること）。

-- (1) orders を購読。★Source は既存の mysql_src を使い回す（1 DB = 1 Source、テーブルは何個でも追加可）
CREATE TABLE orders (
  id         INT,
  user_id    INT,
  amount     INT,
  status     VARCHAR,
  created_at TIMESTAMPTZ,
  PRIMARY KEY (id)
) FROM mysql_src TABLE 'appdb.orders';

-- (2) users と JOIN したレポート。★どちらの元テーブルが変わっても自動で更新され続ける
CREATE MATERIALIZED VIEW orders_report AS
SELECT
  o.id         AS order_id,
  u.name       AS user_name,
  u.email      AS email,
  o.amount     AS amount,
  o.status     AS status,
  o.created_at AS created_at
FROM orders o
JOIN users u ON o.user_id = u.id;

-- (3) MySQL の orders_report へ書き戻す
CREATE SINK orders_report_sink
FROM orders_report
WITH (
  connector   = 'jdbc',
  jdbc.url    = 'jdbc:mysql://host.docker.internal:3306/appdb?user=app&password=apppass',
  table.name  = 'orders_report',
  type        = 'upsert',
  primary_key = 'order_id'
);
