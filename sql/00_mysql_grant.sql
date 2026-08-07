-- MySQL 側で実行する（RisingWave ではない）。
-- CDC 用に、レプリケーション権限を持つユーザを用意する。
-- 既存の app ユーザに付与してもよいが、専用ユーザを作るのが安全。

CREATE USER IF NOT EXISTS 'rwcdc'@'%' IDENTIFIED BY 'rwcdcpass';

-- CDC（binlog 読み取り）に必要な最小権限
GRANT SELECT, RELOAD, SHOW DATABASES, REPLICATION SLAVE, REPLICATION CLIENT
  ON *.* TO 'rwcdc'@'%';

FLUSH PRIVILEGES;
