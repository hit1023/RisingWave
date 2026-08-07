-- MySQL 側で実行するデモ用スキーマ＆初期データ。
--   docker exec -i mysql mysql -uroot -prootpass appdb < sql/20_demo_mysql.sql
-- 実行後、sql/10_source_and_sink.sql を RisingWave 側で流すと同期が始まる。

DROP TABLE IF EXISTS users;
DROP TABLE IF EXISTS users_enriched;

-- 元テーブル（CDC のソース）
CREATE TABLE users (
  id         INT PRIMARY KEY,
  name       VARCHAR(100),
  email      VARCHAR(200),
  updated_at TIMESTAMP DEFAULT CURRENT_TIMESTAMP ON UPDATE CURRENT_TIMESTAMP
);

-- 書き戻し先（Sink のターゲット）。MV の出力列に合わせておく
CREATE TABLE users_enriched (
  id         INT PRIMARY KEY,
  name_upper VARCHAR(100),
  email      VARCHAR(200),
  updated_at TIMESTAMP NULL
);

INSERT INTO users (id, name, email) VALUES
  (1, 'alice', 'alice@example.com'),
  (2, 'bob',   'bob@example.com'),
  (3, 'carol', 'carol@example.com');

-- 動作確認用の変更例（同期開始後に実行して users_enriched への伝播を観察する）:
--   INSERT INTO users (id, name, email) VALUES (4, 'dave', 'dave@example.com');
--   UPDATE users SET name = 'robert', email = 'robert@example.com' WHERE id = 2;
--   DELETE FROM users WHERE id = 3;
