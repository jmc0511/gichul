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

# DSM 작업 스케줄러는 PATH 가 빈약해서 docker 를 못 찾는다
PATH="$PATH:/usr/local/bin:/usr/bin:/bin:/usr/syno/bin"
export PATH

APP=${APP:-/volume1/docker/gichul}
CONTAINER=${CONTAINER:-gichul-worker}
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

command -v docker >/dev/null 2>&1 || { echo "docker 를 찾지 못했습니다. Container Manager 가 켜져 있는지 보세요."; exit 1; }

# 처리기가 읽는 파일들 (rev.mjs 의 CODE_FILES 와 같은 차례여야 한다)
FILES="runner.mjs queue.mjs rev.mjs package.json PROMPT-exam.md PROMPT-summary.md PROMPT-explain.md PROMPT-past.md PROMPT-ink.md PROMPT-ink-text.md PROMPT-critique.md PROMPT-tutor.md PROMPT-deck.md"

# rev.mjs 와 똑같은 지문을 셸만으로 낸다 (나스 호스트에는 node 가 없다).
# 이름 + NUL + 내용 + NUL 을 차례로 이어 붙여 sha256, 앞 10자.
hash_stdin() {
  if command -v sha256sum >/dev/null 2>&1; then sha256sum | cut -d" " -f1
  else openssl dgst -sha256 | sed "s/^.*= *//"; fi
}
rev_of() {
  ( cd "$1" || exit 1
    for f in $FILES; do printf "%s" "$f"; printf "\000"; cat "$f"; printf "\000"; done
  ) | hash_stdin | cut -c1-10
}

# DSM 작업 스케줄러는 출력을 따로 켜지 않으면 안 보여 준다. 중요한 줄은 파일로도 남긴다.
# (bash 의 >(tee) 는 여기서 못 쓴다 — 나스의 sh 는 그 문법을 모른다)
LOG="$APP/update.log"
note() { echo "$1"; echo "$(date '+%Y-%m-%d %H:%M:%S') $1" >> "$LOG" 2>/dev/null || true; }

TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT

note "내려받는 중: $REPO ($BRANCH)"
curl -fsSL "https://codeload.github.com/$REPO/tar.gz/refs/heads/$BRANCH" | tar xz -C "$TMP"
SRC=$(find "$TMP" -maxdepth 1 -type d -name 'gichul-*' | head -1)
[ -d "$SRC/nas" ] || { echo "내려받은 것이 이상합니다"; exit 1; }

# 처리기가 읽는 파일만 덮어쓴다. 목록은 rev.mjs 가 들고 있는 것과 같아야 한다
for f in $FILES; do
  [ -f "$SRC/nas/$f" ] || { echo "빠진 파일: $f"; exit 1; }
done

# 바뀐 게 없으면 아무것도 하지 않는다.
# 예약 실행으로 돌릴 때 중요하다 — 괜히 재시작하면 쓰고 있던 시험지가 끊긴다.
NEW=$(rev_of "$SRC/nas")
OLD=$(cat "$APP/.deployed-rev" 2>/dev/null || echo none)
if [ "$NEW" = "$OLD" ]; then
  note "바뀐 것 없음 ($NEW) — 그대로 둡니다"
  exit 0
fi
note "새 코드: $OLD -> $NEW"

for f in $FILES; do cp -f "$SRC/nas/$f" "$APP/$f"; done
note "파일 복사 완료"

cd "$APP"
# 컨테이너 이름으로 먼저 돌린다. 이 나스는 compose 프로젝트 이름이 'g' 라서
# 폴더 이름으로 프로젝트를 짐작하는 docker compose 는 서비스를 못 찾는다.
started_at() { docker inspect -f "{{.State.StartedAt}}" "$CONTAINER" 2>/dev/null || echo ""; }
BEFORE=$(started_at)
[ -n "$BEFORE" ] || { note "'$CONTAINER' 컨테이너를 찾지 못했습니다 (docker ps -a 로 이름을 확인해 주세요)"; exit 1; }

if docker restart "$CONTAINER" >/dev/null 2>&1; then :
elif docker compose restart "$CONTAINER" >/dev/null 2>&1; then :
elif docker-compose restart "$CONTAINER" >/dev/null 2>&1; then :
else note "재시작 명령이 실패했습니다"; exit 1; fi

# **정말 다시 떴는지** 본다. 여기가 지난번에 빠져 있었다:
# 파일만 복사하고 재시작이 안 됐는데도 성공으로 치고 .deployed-rev 를 적는 바람에,
# 그다음부터는 '바뀐 것 없음'으로 넘어가 영영 반영되지 않았다.
i=0
while [ $i -lt 20 ]; do
  AFTER=$(started_at)
  [ -n "$AFTER" ] && [ "$AFTER" != "$BEFORE" ] && break
  i=$((i + 1)); sleep 2
done
if [ "${AFTER:-}" = "$BEFORE" ] || [ -z "${AFTER:-}" ]; then
  note "재시작이 안 됐습니다 (시작 시각이 그대로: $BEFORE)"
  exit 1
fi
note "처리기 다시 시작됨 ($AFTER)"

GOT=$(rev_of "$APP")
if [ "$GOT" = "$NEW" ]; then
  echo "$NEW" > "$APP/.deployed-rev"   # 재시작을 확인한 뒤에만 적는다
  note "확인 완료 · 코드 지문 $GOT"
else
  note "지문이 안 맞습니다 (기대 $NEW, 실제 ${GOT:-읽지 못함})"
  exit 1
fi
