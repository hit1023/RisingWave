-- MySQL 側で実行。注文テーブルを同期対象に追加するデモ。
--   docker exec -i mysql mysql -uroot -prootpass appdb < sql/30_orders_mysql.sql

-- 元テーブル: 注文（CDC ソース）
CREATE TABLE orders (
  id         INT PRIMARY KEY,
  user_id    INT,
  amount     INT,
  status     VARCHAR(20),
  created_at TIMESTAMP DEFAULT CURRENT_TIMESTAMP
);

-- 書き戻し先: ユーザー名付き注文レポート（MV orders_report の出力列に合わせる）
CREATE TABLE orders_report (
  order_id   INT PRIMARY KEY,
  user_name  VARCHAR(100),
  email      VARCHAR(200),
  amount     INT,
  status     VARCHAR(20),
  created_at TIMESTAMP NULL
);

INSERT INTO orders (id, user_id, amount, status) VALUES
  (100, 1, 3000, 'paid'),
  (101, 2, 1500, 'pending');

-- 同期開始後に試す変更例（どちらのテーブルを変えてもレポートが追従する）:
--   INSERT INTO orders (id, user_id, amount, status) VALUES (102, 4, 9800, 'paid');
--   UPDATE users SET name = 'alice_smith' WHERE id = 1;   -- users を変えると該当ユーザーの全注文が更新される
