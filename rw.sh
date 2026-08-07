#!/usr/bin/env bash
# RisingWave の対話SQLシェルに入る（PostgreSQL 互換）。
# 使い方:
#   ./rw.sh                 … 対話シェルに入る（\q で抜ける）
#   ./rw.sh "SELECT 1;"     … 1発だけ実行して抜ける
#   ./rw.sh < ファイル.sql   … ファイルをまとめて流す
set -euo pipefail
if [ "$#" -ge 1 ]; then
  exec docker run --rm -i --add-host host.docker.internal:host-gateway postgres:16-alpine \
    psql -h host.docker.internal -p 4566 -d dev -U root -c "$1"
else
  exec docker run --rm -i --add-host host.docker.internal:host-gateway postgres:16-alpine \
    psql -h host.docker.internal -p 4566 -d dev -U root
fi
