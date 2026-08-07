#!/usr/bin/env bash
# MySQL(appdb) の対話SQLシェルに入る。
# 使い方:
#   ./my.sh                 … 対話シェルに入る（exit で抜ける）
#   ./my.sh "SELECT 1;"     … 1発だけ実行して抜ける
#   ./my.sh < ファイル.sql   … ファイルをまとめて流す
set -euo pipefail
if [ "$#" -ge 1 ]; then
  exec docker exec -i mysql mysql -uroot -prootpass appdb -e "$1"
else
  exec docker exec -it mysql mysql -uroot -prootpass appdb
fi
