-- 서술형 첨삭 (학생이 쓴 답안 → 모범답안·자료와 견줘 고쳐 줌)
-- Supabase 대시보드 > SQL Editor 에 붙여넣고 Run 한 번.
--
-- 지금 기추리는 서술형을 내주고 "모범답안과 비교해 보세요"로 끝난다. 학생은 자기 답이
-- 왜 모자란지 모른 채 혼자 점수를 매긴다. 그 자리를 메운다.
-- 손글씨(ink)와 같은 구조다 — 출제 횟수를 깎지 않고, IP별 상한만 둔다.

create table if not exists public.critiques (
  id          uuid primary key default gen_random_uuid(),
  created_at  timestamptz not null default now(),
  client_ip   text,
  exam_id     uuid not null references public.exams(id) on delete cascade,
  q_index     int not null,
  answer      text not null,                       -- 학생이 쓴 답안
  status      text not null default 'pending',     -- pending | working | done | error
  verdict     text,                                -- 잘함 | 보통 | 모자람
  feedback    jsonb,                               -- {good:[…], miss:[…], fix:[…], score:"3/5"}
  error       text,
  started_at  timestamptz,
  finished_at timestamptz
);
create index if not exists critiques_pending on public.critiques (status, created_at);
create index if not exists critiques_by_ip on public.critiques (client_ip, created_at desc);

alter table public.critiques enable row level security;
revoke all on public.critiques from anon, authenticated;   -- 아래 함수로만 드나든다

alter table public.limits add column if not exists critique_per_ip int not null default 40;

/* 첨삭 요청. 돌려주는 id 로 결과를 받아 간다.
   막힐 때 reason: empty · too_long · no_exam · limit_ip · open */
create or replace function public.critique_new(exam uuid, idx int, answer text)
returns jsonb
language plpgsql security definer set search_path = public as $$
#variable_conflict use_variable
declare ip text := client_ip(); cap int; n int; new_id uuid;
begin
  if answer is null or length(btrim(answer)) < 10 then
    return jsonb_build_object('ok', false, 'reason', 'empty');
  end if;
  if length(answer) > 12000 then return jsonb_build_object('ok', false, 'reason', 'too_long'); end if;
  if not exists (select 1 from exams e where e.id = exam) then
    return jsonb_build_object('ok', false, 'reason', 'no_exam');
  end if;
  if idx is null or idx < 0 or idx > 200 then return jsonb_build_object('ok', false, 'reason', 'no_exam'); end if;

  select critique_per_ip into cap from limits where id = 1;
  select count(*) into n from critiques c where c.client_ip = ip and c.created_at > now() - interval '1 day';
  if n >= cap then return jsonb_build_object('ok', false, 'reason', 'limit_ip'); end if;

  select count(*) into n from critiques c
   where c.client_ip = ip and c.status in ('pending', 'working') and c.created_at > now() - interval '5 minutes';
  if n >= 2 then return jsonb_build_object('ok', false, 'reason', 'open'); end if;

  insert into critiques (client_ip, exam_id, q_index, answer)
  values (ip, exam, idx, answer) returning id into new_id;
  return jsonb_build_object('ok', true, 'id', new_id);
end;
$$;

/* 결과 받아 가기. 답안 원문은 돌려주지 않는다 (이미 보낸 쪽이 들고 있다) */
create or replace function public.critique_get(c_id uuid)
returns jsonb
language sql security definer set search_path = public as $$
  select coalesce(
    (select jsonb_build_object('status', c.status, 'verdict', c.verdict,
                               'feedback', c.feedback, 'error', c.error)
       from critiques c where c.id = c_id),
    jsonb_build_object('status', 'gone'))
$$;

revoke all on function public.critique_new(uuid, int, text) from public;
revoke all on function public.critique_get(uuid) from public;
grant execute on function public.critique_new(uuid, int, text) to anon, authenticated;
grant execute on function public.critique_get(uuid) to anon, authenticated;

/* 청소: 답안은 학생이 쓴 글이라 오래 들고 있지 않는다 (처리기가 하루 한 번 부른다) */
create or replace function public.purge_old_critiques(keep_hours int default 72)
returns int
language plpgsql security definer set search_path = public as $$
declare n int;
begin
  delete from critiques where created_at < now() - make_interval(hours => keep_hours);
  get diagnostics n = row_count;
  return n;
end;
$$;
revoke all on function public.purge_old_critiques(int) from public, anon, authenticated;
grant execute on function public.purge_old_critiques(int) to service_role;

-- 확인
select critique_per_ip from limits where id = 1;
