// 기출 출제실 대기열 도구 (NAS 컨테이너용)
// runner.mjs 가 함수로 가져다 쓰고, 손으로도 쓸 수 있다:
//   node queue.mjs list | fail <id> <사유> | cleanup
// 환경변수: SUPABASE_URL, SUPABASE_SECRET

const URL_ = (process.env.SUPABASE_URL || "").replace(/\/$/, "");
const KEY = process.env.SUPABASE_SECRET || "";
if (!URL_ || !KEY) { console.error("SUPABASE_URL / SUPABASE_SECRET 환경변수가 필요합니다"); process.exit(2); }

export const SUPABASE_URL = URL_;
export const SUPABASE_SECRET = KEY;

function headers() {
  const h = {
    apikey: KEY,
    "Content-Type": "application/json",
    Prefer: "return=representation",
    // 브라우저처럼 보이면 Supabase가 비밀 키를 거부함
    "User-Agent": "gichul-queue/1.0"
  };
  if (KEY.startsWith("eyJ")) h.Authorization = "Bearer " + KEY;
  return h;
}

async function call(method, path, body) {
  const res = await fetch(URL_ + "/rest/v1" + path, { method, headers: headers(), body: body ? JSON.stringify(body) : undefined });
  const text = await res.text();
  if (!res.ok) throw new Error(`${res.status} ${text}`);
  return text ? JSON.parse(text) : null;
}

export async function pending() {
  return call("GET", "/requests?status=eq.pending&select=id,created_at,subject,files,pages&order=created_at.asc");
}

/** 요청을 '출제 중'으로 잡고 지시·자료를 돌려줌. 이미 다른 곳이 잡았으면 null */
export async function claim(id) {
  const now = new Date().toISOString();
  const got = await call("PATCH", `/requests?id=eq.${id}&status=eq.pending`, { status: "working", progress: "자료 읽는 중", started_at: now, touched_at: now });
  if (!got.length) return null;
  const [row] = await call("GET", `/requests?id=eq.${id}&select=instructions,material,images,retry_of,regen_exam,regen_idx,kind,fast`);
  return row;
}

/** 시험지 문제 목록 */
export async function examQuestions(examId) {
  const [e] = await call("GET", `/exams?id=eq.${examId}&select=questions`);
  return e?.questions || null;
}

/** '이 문제만 다시': 시험지의 idx번 문제를 바꾸고 요청을 완료로 */
export async function finishRegen(id, examId, idx, question) {
  const qs = await examQuestions(examId);
  if (!qs || idx < 0 || idx >= qs.length) throw new Error("바꿀 시험지·문제를 찾지 못함");
  qs[idx] = question;
  await call("PATCH", `/exams?id=eq.${examId}`, { questions: qs });
  await call("PATCH", `/requests?id=eq.${id}`, { status: "done", exam_id: examId, progress: null, material: "", images: null, finished_at: new Date().toISOString() });
}

/** 다시 출제한 요청이면, 앞서 같은 자료로 낸 시험지들의 문제 (최대 5번 거슬러 올라감) */
export async function earlierQuestions(retryOf) {
  const out = [];
  let id = retryOf;
  for (let depth = 0; id && depth < 5; depth++) {
    const [r] = await call("GET", `/requests?id=eq.${id}&select=exam_id,retry_of`);
    if (!r) break;
    if (r.exam_id) {
      const [e] = await call("GET", `/exams?id=eq.${r.exam_id}&select=questions`);
      for (const q of e?.questions || []) if (q?.question) out.push(String(q.question));
    }
    id = r.retry_of;
  }
  return out;
}

/* ---------- 문제 신고 자동 처리 ---------- */
/** 아직 손대지 않은 신고 (문제마다 묶기 전) */
export async function openReports() {
  return call("GET", "/reports?resolved_at=is.null&auto_status=is.null&select=exam_id,q_index&order=created_at.asc&limit=20");
}

/** 지워진 시험지를 신고에 남겨 둔 백업으로 되살린다. 되살렸으면 true */
export async function restoreExam(examId) {
  const [r] = await call("GET", `/reports?exam_id=eq.${examId}&exam_backup=not.is.null&select=exam_backup&order=created_at.desc&limit=1`);
  const b = r?.exam_backup;
  if (!b?.id || !b.questions) return false;
  // request_id 는 비운다 — 자료 요청은 이미 지워졌고, 되살린 시험지는 거기에 매이지 않는다
  await call("POST", "/exams", {
    id: b.id, title: b.title || "되살린 시험지", subject: b.subject ?? null,
    kind: b.kind || "exam", questions: b.questions, sections: b.sections ?? null, request_id: null
  });
  return true;
}

/** 한 문제에 대한 열린 신고를 모두 '처리 중'으로 잡음. 다른 곳이 잡았으면 빈 배열 */
export async function claimReports(examId, idx) {
  return call("PATCH", `/reports?exam_id=eq.${examId}&q_index=eq.${idx}&resolved_at=is.null&auto_status=is.null`, { auto_status: "working", auto_at: new Date().toISOString() });
}

/** 시험지를 만든 원래 요청의 자료 (14일 지나면 material 이 비어 있음) */
export async function examSource(examId) {
  const [r] = await call("GET", `/requests?exam_id=eq.${examId}&regen_exam=is.null&select=instructions,material,images&limit=1`);
  return r || null;
}

/** 문제 idx를 바꿈. 그 사이 다른 데서 바뀌었으면 false */
export async function replaceQuestion(examId, idx, before, after) {
  const qs = await examQuestions(examId);
  if (!qs || JSON.stringify(qs[idx]) !== JSON.stringify(before)) return false;
  qs[idx] = after;
  await call("PATCH", `/exams?id=eq.${examId}`, { questions: qs });
  return true;
}

/** 잡아 둔 신고들에 결과를 기록. resolve=true 면 관리자 '처리할 신고'에서 빠짐 */
export async function closeReports(examId, idx, fields, resolve) {
  const now = new Date().toISOString();
  return call("PATCH", `/reports?exam_id=eq.${examId}&q_index=eq.${idx}&auto_status=eq.working`,
    { ...fields, auto_at: now, ...(resolve ? { resolved_at: now } : {}) });
}

/** 처리기가 꺼지며 '처리 중'에 멈춘 신고를 다시 열기 */
export async function resetStaleReports() {
  const cutoff = new Date(Date.now() - 30 * 60 * 1000).toISOString();
  const rows = await call("PATCH", `/reports?auto_status=eq.working&auto_at=lt.${encodeURIComponent(cutoff)}`, { auto_status: null, auto_at: null });
  return rows.length;
}

/* ---------- 서술형 첨삭 (critiques) ----------
   손글씨(ink)와 같은 흐름이다. 다만 결과가 JSON 한 덩어리이고, 답안 원문은
   끝나면 바로 비운다 — 학생이 쓴 글을 처리기가 오래 들고 있을 이유가 없다. */
export async function critiquePending() {
  return call("GET", "/critiques?status=eq.pending&select=id&order=created_at.asc&limit=5");
}
export async function critiqueClaim(id) {
  const got = await call("PATCH", `/critiques?id=eq.${id}&status=eq.pending`, { status: "working", started_at: new Date().toISOString() });
  if (!got.length) return null;   // 다른 처리기가 가져감
  const [row] = await call("GET", `/critiques?id=eq.${id}&select=exam_id,q_index,answer`);
  return row;
}
export async function critiqueFinish(id, verdict, feedback) {
  await call("PATCH", `/critiques?id=eq.${id}`, { status: "done", verdict, feedback, answer: "", finished_at: new Date().toISOString() });
}
export async function critiqueFail(id, reason) {
  await call("PATCH", `/critiques?id=eq.${id}`, { status: "error", error: String(reason).slice(0, 200), answer: "", finished_at: new Date().toISOString() });
}
export async function critiqueResetStale(minutes = 10) {
  const since = new Date(Date.now() - minutes * 60 * 1000).toISOString();
  const rows = await call("PATCH", `/critiques?status=eq.working&started_at=lt.${since}`, { status: "pending", started_at: null });
  return rows.length;
}
export async function purgeCritiques(hours = 72) {
  return rpc("purge_old_critiques", { keep_hours: hours });
}
/** 시험지 한 문제 (첨삭에 쓸 문제·모범답안·해설) */
export async function examQuestion(examId, idx) {
  const [e] = await call("GET", `/exams?id=eq.${examId}&select=questions,title,subject&limit=1`);
  if (!e || !Array.isArray(e.questions)) return null;
  const q = e.questions[idx];
  return q ? { q, title: e.title, subject: e.subject } : null;
}

/* ---------- AI 튜터 (tutor) ----------
   첨삭과 같은 흐름인데, 사람이 화면 앞에서 기다리므로 맥락을 작게 잡고 짧게 끊는다. */
export async function tutorPending() {
  return call("GET", "/tutor?status=eq.pending&select=id&order=created_at.asc&limit=5");
}
export async function tutorClaim(id) {
  const got = await call("PATCH", `/tutor?id=eq.${id}&status=eq.pending`, { status: "working", started_at: new Date().toISOString() });
  if (!got.length) return null;
  const [row] = await call("GET", `/tutor?id=eq.${id}&select=exam_id,q_index,ask,history`);
  return row;
}
export async function tutorFinish(id, answer) {
  await call("PATCH", `/tutor?id=eq.${id}`, { status: "done", answer, ask: "", history: null, finished_at: new Date().toISOString() });
}
export async function tutorFail(id, reason) {
  await call("PATCH", `/tutor?id=eq.${id}`, { status: "error", error: String(reason).slice(0, 200), ask: "", history: null, finished_at: new Date().toISOString() });
}
export async function tutorResetStale(minutes = 5) {
  const since = new Date(Date.now() - minutes * 60 * 1000).toISOString();
  const rows = await call("PATCH", `/tutor?status=eq.working&started_at=lt.${since}`, { status: "pending", started_at: null });
  return rows.length;
}
export async function purgeTutor(hours = 48) { return rpc("purge_old_tutor", { keep_hours: hours }); }

/* ---------- 요청에 딸린 그림 (Storage: request-images) ---------- */
const BUCKET = "request-images";
function storageHeaders(extra = {}) {
  const h = { apikey: KEY, "User-Agent": "gichul-queue/1.0", ...extra };
  if (KEY.startsWith("eyJ")) h.Authorization = "Bearer " + KEY;
  return h;
}

export async function downloadImage(path, bucket = BUCKET) {
  const res = await fetch(`${URL_}/storage/v1/object/${bucket}/${path}`, { headers: storageHeaders() });
  if (!res.ok) throw new Error(`그림 받기 실패 ${res.status} ${await res.text()}`);
  return Buffer.from(await res.arrayBuffer());
}

/** 시험지용 그림 저장소(exam-figures, 공개 주소)에 올림 */
export async function uploadFigure(path, buf) {
  const res = await fetch(`${URL_}/storage/v1/object/exam-figures/${path}`, {
    method: "POST", headers: storageHeaders({ "Content-Type": "image/jpeg", "x-upsert": "true" }), body: buf
  });
  if (!res.ok) throw new Error(`그림 올리기 실패 ${res.status} ${await res.text()}`);
}

export async function deleteImages(paths) {
  if (!paths?.length) return;
  try {
    await fetch(`${URL_}/storage/v1/object/${BUCKET}`, {
      method: "DELETE", headers: storageHeaders({ "Content-Type": "application/json" }),
      body: JSON.stringify({ prefixes: paths })
    });
  } catch (e) {}
}

/** 30분 넘게 '출제 중'에 멈춘 요청만 다시 대기로 돌림 (다른 처리기가 작업 중인 건 건드리지 않음) */
/** 처리기가 중간에 죽어 '출제 중'으로 멈춘 요청을 다시 대기열로.
    기준은 **마지막으로 손댄 시각(touched_at)** 이고 3분이다.
    created_at 기준 30분이던 때는, 재빌드로 끊긴 요청이 화면에서 30분 가까이 멈춰 있었다.
    돌고 있는 요청은 setProgress 가 touched_at 을 계속 밀어 주므로 걸리지 않는다. */
export async function resetStale(minutes = 3) {
  const cutoff = new Date(Date.now() - minutes * 60 * 1000).toISOString();
  const rows = await call("PATCH", `/requests?status=eq.working&touched_at=lt.${encodeURIComponent(cutoff)}`, { status: "pending", progress: null });
  return rows.length;
}

/** 진행 상황 기록. 요청이 취소(삭제)됐으면 false */
export async function setProgress(id, progress) {
  // touched_at 만 민다. started_at 을 밀면 finished_at - started_at 이 '걸린 시간'이 아니게 된다
  const rows = await call("PATCH", `/requests?id=eq.${id}&status=eq.working`, { progress, touched_at: new Date().toISOString() });
  return rows.length > 0;
}

/** 요청이 아직 살아 있는지 (사용자가 취소하면 행이 지워짐) */
export async function stillWanted(id) {
  const rows = await call("GET", `/requests?id=eq.${id}&select=id`);
  return rows.length > 0;
}

export async function finish(id, exam, kind = "exam") {
  // 요약·설명은 문항이 없다. questions 는 not null 이라 빈 배열을 넣고 본문은 sections 에 담는다.
  // 쓰기 연습(덱)은 '쓰기 문항 묶음'이라 시험지와 같은 자리에 담는다.
  const body = kind === "exam" || kind === "deck"
    ? { questions: exam.questions, sections: null }
    : { questions: [], sections: exam.sections };
  const [saved] = await call("POST", "/exams", {
    request_id: id, kind,
    title: String(exam.title || (kind === "summary" ? "요약" : kind === "explain" ? "설명" : kind === "deck" ? "쓰기 연습" : "예상 기출문제")),
    subject: String(exam.subject || ""),
    ...body
  });
  // 자료(material)는 "같은 자료로 다시 출제"를 위해 남겨 둠 → 14일 뒤 purge_old_requests 가 비움
  await call("PATCH", `/requests?id=eq.${id}`, { status: "done", exam_id: saved.id, progress: null, finished_at: new Date().toISOString() });
  return saved.id;
}

export async function failReq(id, reason, detail) {
  await call("PATCH", `/requests?id=eq.${id}`, {
    status: "error", error: String(reason || "출제 실패").slice(0, 200), progress: null,
    finished_at: new Date().toISOString(), fail_detail: detail ? String(detail).slice(0, 1000) : null
  });
}

/** 처리기가 살아 있다는 표시 (관리자 화면용) */
/** 운영 한도. 지금은 동시 처리 수만 쓴다 (컨테이너를 다시 만들지 않고 바꾸려고 DB 에 둔다) */
export async function limits() {
  const [row] = await call("GET", "/limits?id=eq.1&select=max_parallel");
  return row || null;
}

export async function heartbeat(info) {
  await call("PATCH", "/worker_status?id=eq.1", { seen_at: new Date().toISOString(), info });
}

/* ---------- 손글씨 수식 인식 ----------
   출제 대기열과 따로 돈다. 사람이 화면 앞에서 기다리는 일이라 먼저, 그리고 짧게 처리한다. */
export async function inkPending() {
  return call("GET", "/ink?status=eq.pending&select=id,created_at&order=created_at.asc&limit=5");
}
/** 인식을 '하는 중'으로 잡고 그림을 돌려줌. 이미 다른 곳이 잡았으면 null */
export async function inkClaim(id) {
  const got = await call("PATCH", `/ink?id=eq.${id}&status=eq.pending`, { status: "working", started_at: new Date().toISOString() });
  if (!got.length) return null;
  const [row] = await call("GET", `/ink?id=eq.${id}&select=png,mode`);
  return row;
}
/** 끝나면 그림은 바로 비운다 (손글씨를 오래 들고 있을 이유가 없다) */
export async function inkFinish(id, latex) {
  await call("PATCH", `/ink?id=eq.${id}`, { status: "done", latex, png: "", finished_at: new Date().toISOString() });
}
export async function inkFail(id, reason) {
  await call("PATCH", `/ink?id=eq.${id}`, { status: "error", error: String(reason).slice(0, 200), png: "", finished_at: new Date().toISOString() });
}
/** 처리기가 중간에 죽어 '하는 중'으로 멈춘 것을 다시 대기열로 */
export async function inkResetStale(minutes = 2) {
  const since = new Date(Date.now() - minutes * 60 * 1000).toISOString();
  const rows = await call("PATCH", `/ink?status=eq.working&started_at=lt.${since}`, { status: "pending", started_at: null });
  return rows.length;
}
export async function purgeInk(keepHours = 24) {
  return rpc("purge_old_ink", { keep_hours: keepHours });
}

/* ---------- 하루 한 번 청소 ---------- */
async function rpc(name, body = {}) {
  return call("POST", "/rpc/" + name, body);
}
async function removeObjects(bucket, paths) {
  for (let i = 0; i < paths.length; i += 100) {
    const res = await fetch(`${URL_}/storage/v1/object/${bucket}`, {
      method: "DELETE", headers: storageHeaders({ "Content-Type": "application/json" }),
      body: JSON.stringify({ prefixes: paths.slice(i, i + 100) })
    });
    if (!res.ok) throw new Error(`${bucket} 지우기 실패 ${res.status} ${await res.text()}`);
  }
}
/** 14일 지난 요청의 자료를 비우고, 어디에서도 안 쓰는 그림 파일을 지움. 지운 개수를 돌려줌 */
export async function cleanup(keepDays = 14) {
  const purged = await rpc("purge_old_requests", { keep_days: keepDays });
  const targets = await rpc("cleanup_targets");
  const byBucket = {};
  for (const t of targets || []) (byBucket[t.bucket] ||= []).push(t.name);
  for (const [bucket, paths] of Object.entries(byBucket)) await removeObjects(bucket, paths);
  return { purged, files: (targets || []).length };
}

/** 사이트에 바로 알림 (실패해도 사이트가 주기적으로 확인하므로 무시) */
export async function broadcast(topic, event, payload) {
  try {
    await fetch(URL_ + "/realtime/v1/api/broadcast", {
      method: "POST", headers: headers(),
      body: JSON.stringify({ messages: [{ topic, event, payload }] })
    });
  } catch (e) {}
}

async function main([cmd, id, arg]) {
  switch (cmd) {
    case "list": {
      const rows = await pending();
      if (!rows.length) return console.log("대기 중인 요청 없음");
      for (const r of rows) console.log(`${r.id}  ${r.created_at}  ${r.pages}쪽  ${r.subject || (r.files || []).join(", ")}`);
      return;
    }
    case "fail":
      await failReq(id, arg);
      return console.log("실패 처리: " + id);
    case "cleanup": {
      const r = await cleanup();
      return console.log(`자료 비운 요청 ${r.purged}개, 지운 그림 ${r.files}개`);
    }
    default:
      throw new Error(`알 수 없는 명령: ${cmd} (list | fail | cleanup)`);
  }
}

if (process.argv[1]?.endsWith("queue.mjs")) {
  main(process.argv.slice(2)).catch((e) => { console.error(e.message); process.exit(1); });
}

/* ---------- 사이트 감시 ---------- */
// 2026-12-18 에 사이트가 404 로 떨어졌는데 아흐레 동안 아무도 몰랐다.
// 상태를 처리기 메모리가 아니라 표에 두는 이유는 supabase-ops-watch.sql 에 적어 뒀다.

export async function opsWatch() {
  const [row] = await call("GET", "/ops_watch?id=eq.1&select=*");
  return row || null;
}

export async function opsWatchSet(patch) {
  await call("PATCH", "/ops_watch?id=eq.1", patch);
}
