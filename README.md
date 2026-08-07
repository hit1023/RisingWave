# RisingWave（ローカル開発用）

`~/docker/mysql` の MySQL 8.0 と連携して、MySQL → 加工 → MySQL のリアルタイムシンクを行うための構成。

## 構成
- `docker-compose.yaml` … RisingWave 本体（single_node モード）
- `sql/00_mysql_grant.sql` … MySQL 側で実行する CDC 用ユーザ作成
- `sql/10_source_and_sink.sql` … RisingWave 側で実行する Source / MV / Sink 定義

RisingWave からは `host.docker.internal:3306` 経由でホスト公開中の MySQL に接続する（両 compose は疎結合）。

## エンドポイント
- SQL（PostgreSQL 互換）: `127.0.0.1:4566`（DB=`dev` / user=`root` / パスワード無し）
- ダッシュボード: http://localhost:5691

## 起動 / 停止
```bash
cd ~/docker/RisingWave
docker compose up -d      # 起動
docker compose down       # 停止（data/ は残る）
docker compose down -v    # ※ data ボリュームごとは使っていないので ./data を手動削除で初期化
```

## 接続方法（ホストに psql が無い場合）
```bash
# 方法A: libpq を入れる
brew install libpq && echo 'export PATH="/opt/homebrew/opt/libpq/bin:$PATH"' >> ~/.bash_profile

# 方法B: Docker の psql を都度使う
docker run --rm -it --add-host host.docker.internal:host-gateway postgres:16-alpine \
  psql -h host.docker.internal -p 4566 -d dev -U root
```

## セットアップ手順
1. MySQL 側で CDC ユーザ作成
   ```bash
   docker exec -i mysql mysql -uroot -prootpass < sql/00_mysql_grant.sql
   ```
2. 同期したい実テーブルを MySQL 側に用意（例: `appdb.users`）し、書き戻し先 `appdb.users_enriched` も作成しておく。
3. RisingWave 側で Source / MV / Sink を作成
   ```bash
   docker run --rm -i --add-host host.docker.internal:host-gateway postgres:16-alpine \
     psql -h host.docker.internal -p 4566 -d dev -U root < sql/10_source_and_sink.sql
   ```
4. MySQL の `users` を INSERT/UPDATE すると、数秒以内に `users_enriched` へ反映される。

## メモ
- MySQL は既に CDC 前提を満たしている（log_bin=ON / binlog_format=ROW / binlog_row_image=FULL / server_id=1）。追加設定・再起動は不要。
- `sql/10_source_and_sink.sql` の列定義は MySQL の実テーブルに合わせて調整すること。
