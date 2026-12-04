#!/bin/sh
# 처리기를 최신 코드로 올린다. 나스에서 이 한 줄만 실행하면 된다:
#   sh /volume1/docker/gichul/update.sh
#
# 왜 있나: 지금까지는 파일을 하나씩 손으로 덮어썼다. 그러다 queue.mjs 하나를 빠뜨려
# 한자 손글씨가 몇 시간 동안 엉뚱하게 읽혔고, 그걸 찾는 데 한참 걸렸다.
# 사람이 고르지 않게 해서 그 실수를 없앤다.
#
# .env 와 docker-compose.yml 은 **건드리지 않는다** (나스에만 있는 설정이다).
# git 이 없어도 되게 tar.gz 로 받는다 (시놀로지 기본 설치에 git 이 없다).
set -eu

APP=${APP:-/volume1/docker/gichul}
REPO=${REPO:-jmc0511/gichul}
BRANCH=${BRANCH:-main}
# 여기는 나스 안에서 돌아가야 한다. 맥에서 실행하면 /volume1 이 없어 엉뚱한 곳에 쏟아진다
if [ ! -d "$APP" ]; then
  echo "'$APP' 폴더가 없습니다."
  echo "이 스크립트는 **나스 안에서** 돌려야 합니다 (맥이 아니라)."
  echo "  · DSM > 제어판 > 작업 스케줄러 > 만들기 > 사용자 정의 스크립트, 또는"
  echo "  · 나스에 SSH 로 들어가서 실행"
  echo "폴더 위치가 다르면: APP=/내/경로 sh update.sh"
  exit 1
fi
if [ ! -f "$APP/docker-compose.yml" ]; then
  echo "'$APP' 이 처리기 폴더가 아닌 것 같습니다 (docker-compose.yml 이 없어요)."
  exit 1
fi

TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT

echo "내려받는 중: $REPO ($BRANCH)"
curl -fsSL "https://codeload.github.com/$REPO/tar.gz/refs/heads/$BRANCH" | tar xz -C "$TMP"
SRC=$(find "$TMP" -maxdepth 1 -type d -name 'gichul-*' | head -1)
[ -d "$SRC/nas" ] || { echo "내려받은 것이 이상합니다"; exit 1; }

# 처리기가 읽는 파일만 덮어쓴다. 목록은 rev.mjs 가 들고 있는 것과 같아야 한다
for f in runner.mjs queue.mjs rev.mjs package.json PROMPT-exam.md PROMPT-summary.md \
         PROMPT-explain.md PROMPT-past.md PROMPT-ink.md PROMPT-ink-text.md PROMPT-critique.md; do
  [ -f "$SRC/nas/$f" ] || { echo "빠진 파일: $f"; exit 1; }
done

# 바뀐 게 없으면 아무것도 하지 않는다.
# 예약 실행으로 돌릴 때 중요하다 — 괜히 재시작하면 쓰고 있던 시험지가 끊긴다.
NEW=$(cd "$SRC/nas" && node rev.mjs 2>/dev/null || docker run --rm -v "$SRC/nas:/s:ro" -w /s node:22-slim node rev.mjs)
OLD=$(cat "$APP/.deployed-rev" 2>/dev/null || echo none)
if [ "$NEW" = "$OLD" ]; then
  echo "바뀐 것 없음 ($NEW) — 그대로 둡니다"
  exit 0
fi
echo "새 코드: $OLD -> $NEW"

for f in runner.mjs queue.mjs rev.mjs package.json PROMPT-exam.md PROMPT-summary.md \
         PROMPT-explain.md PROMPT-past.md PROMPT-ink.md PROMPT-ink-text.md PROMPT-critique.md; do
  cp -f "$SRC/nas/$f" "$APP/$f"
done
echo "파일 복사 완료"

cd "$APP"
if docker compose version >/dev/null 2>&1; then DC="docker compose"; else DC="docker-compose"; fi
$DC restart gichul-worker
echo "처리기 다시 시작"

# 올라간 코드가 맞는지 지문으로 확인한다 (컨테이너 안에서 읽는 그대로)
sleep 5
GOT=$(docker exec gichul-worker node /app/src/rev.mjs 2>/dev/null || echo "")
if [ "$GOT" = "$NEW" ]; then
  echo "$NEW" > "$APP/.deployed-rev"
  echo "확인 완료 · 코드 지문 $GOT"
else
  echo "지문이 안 맞습니다 (기대 $NEW, 실제 ${GOT:-읽지 못함}) — 다시 시도해 주세요"
  exit 1
fi
