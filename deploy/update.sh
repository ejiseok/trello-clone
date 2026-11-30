#!/usr/bin/env bash
# EC2에서 최신 코드를 받아 다시 배포한다. (최초 세팅이 끝난 뒤에 사용)
# 사용법: cd ~/trello-clone && bash deploy/update.sh
set -euo pipefail

REPO_DIR="$(cd "$(dirname "$0")/.." && pwd)"
cd "$REPO_DIR"

echo "==> git pull"
git pull --ff-only

echo "==> backend: 의존성 + 마이그레이션"
cd "$REPO_DIR/backend"
uv sync --frozen --no-dev
uv run --no-dev alembic upgrade head

echo "==> frontend: 빌드"
cd "$REPO_DIR/frontend"
npm ci
npm run build

echo "==> frontend: 배포 디렉터리로 복사"
sudo rsync -a --delete "$REPO_DIR/frontend/dist/" /var/www/trello/

echo "==> backend 재시작"
sudo systemctl restart trello-backend
sleep 2
curl -fsS http://127.0.0.1/api/health && echo
echo "==> 완료"
