-- RisingWave 側で実行する（psql -h 127.0.0.1 -p 4566 -d dev -U root）。
-- 例として MySQL(appdb) の users テーブルを取り込み、加工して別テーブルへ書き戻す。

------------------------------------------------------------
-- 1) CDC 接続（データベース単位のコネクション）
------------------------------------------------------------
CREATE SOURCE mysql_src WITH (
  connector = 'mysql-cdc',
  hostname  = 'host.docker.internal',  -- ホスト経由で MySQL:3306 に接続
  port      = '3306',
  username  = 'rwcdc',
  password  = 'rwcdcpass',
  database.name = 'appdb',
  server.id = '5001'                    -- MySQL の server_id(=1) と重複しない任意の値
);

------------------------------------------------------------
-- 2) 取り込むテーブルを定義（MySQL 側の users を購読）
--    ※ MySQL 側の実テーブルの列に合わせて調整してください
------------------------------------------------------------
CREATE TABLE users (
  id         INT,
  name       VARCHAR,
  email      VARCHAR,
  updated_at TIMESTAMPTZ,                -- MySQL の timestamp は RisingWave では TIMESTAMPTZ に対応
  PRIMARY KEY (id)
) FROM mysql_src TABLE 'appdb.users';

------------------------------------------------------------
-- 3) 加工（マテリアライズドビュー）: リアルタイムに更新され続ける
------------------------------------------------------------
CREATE MATERIALIZED VIEW users_enriched AS
SELECT
  id,
  UPPER(name) AS name_upper,
  email,
  updated_at
FROM users;

------------------------------------------------------------
-- 4) MySQL へ書き戻す（Sink）
--    書き戻し先テーブルは MySQL 側にあらかじめ作成しておくこと
------------------------------------------------------------
CREATE SINK users_sink
FROM users_enriched
WITH (
  connector   = 'jdbc',
  jdbc.url    = 'jdbc:mysql://host.docker.internal:3306/appdb?user=app&password=apppass',
  table.name  = 'users_enriched',
  type        = 'upsert',
  primary_key = 'id'
);
