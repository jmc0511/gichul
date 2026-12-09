-- AI 튜터: 문항 하나를 두고 짧게 주고받는 대화.
-- Supabase 대시보드 > SQL Editor 에 붙여넣고 Run 한 번.
--
-- 왜 '문항별'인가: 기추리는 해설까지 주고 끝난다. 해설을 읽어도 모르겠을 때 되물을 데가 없었다.
-- 자료 전체를 아는 챗봇으로 만들지 않은 이유 셋 —
--   1) 맥락이 크면 느리고(출제가 입력 4만 토큰) 계정 한도를 금방 먹는다. 문항 하나면 1~2천 토큰이다
--   2) 대화는 몇 초 안에 와야 한다. 출제처럼 1분을 기다리게 할 수 없다
--   3) 자료 원문은 14일 뒤 지워진다. 문항과 해설은 exams 에 남으니 오래 간다
-- 손글씨(ink)·첨삭(critiques)과 같은 구조다. 출제 횟수를 깎지 않고 IP별 상한만 둔다.

create table if not exists public.tutor (
  id          uuid primary key default gen_random_uuid(),
  created_at  timestamptz not null default now(),
  client_ip   text,
  exam_id     uuid not null,                       -- 지워진 시험지도 대화는 남는다 (외래키 없음)
  q_index     int not null,
  ask         text not null,                       -- 이번에 물어본 것
  history     jsonb,                               -- [{q,a}, …] 최근 몇 번만
  status      text not null default 'pending',     -- pending | working | done | error
  answer      text,
  error       text,
  started_at  timestamptz,
  finished_at timestamptz
);
create index if not exists tutor_pending on public.tutor (status, created_at);
create index if not exists tutor_by_ip on public.tutor (client_ip, created_at desc);

alter table public.tutor enable row level security;
revoke all on public.tutor from anon, authenticated;   -- 아래 함수로만 드나든다

alter table public.limits add column if not exists tutor_per_ip int not null default 60;

/* 물어보기. 막힐 때 reason: empty · too_long · no_exam · limit_ip · open */
create or replace function public.tutor_new(exam uuid, idx int, ask text, history jsonb default null)
returns jsonb
language plpgsql security definer set search_path = public as $$
#variable_conflict use_variable
declare ip text := client_ip(); cap int; n int; new_id uuid;
begin
  if ask is null or length(btrim(ask)) < 2 then return jsonb_build_object('ok', false, 'reason', 'empty'); end if;
  if length(ask) > 2000 then return jsonb_build_object('ok', false, 'reason', 'too_long'); end if;
  if idx is null or idx < 0 or idx > 200 then return jsonb_build_object('ok', false, 'reason', 'no_exam'); end if;
  -- 대화가 길어지면 맥락도 비용도 커진다. 보내 온 것 중 뒤 6개만 받는다
  if history is not null and jsonb_typeof(history) <> 'array' then history := null; end if;

  select tutor_per_ip into cap from limits where id = 1;
  select count(*) into n from tutor t where t.client_ip = ip and t.created_at > now() - interval '1 day';
  if n >= cap then return jsonb_build_object('ok', false, 'reason', 'limit_ip'); end if;

  select count(*) into n from tutor t
   where t.client_ip = ip and t.status in ('pending', 'working') and t.created_at > now() - interval '3 minutes';
  if n >= 2 then return jsonb_build_object('ok', false, 'reason', 'open'); end if;

  insert into tutor (client_ip, exam_id, q_index, ask, history)
  values (ip, exam, idx, ask, case when history is null then null
          else (select jsonb_agg(x) from (select x from jsonb_array_elements(history) x
                offset greatest(0, jsonb_array_length(history) - 6)) s) end)
  returning id into new_id;
  return jsonb_build_object('ok', true, 'id', new_id);
end;
$$;

create or replace function public.tutor_get(t_id uuid)
returns jsonb
language sql security definer set search_path = public as $$
  select coalesce(
    (select jsonb_build_object('status', t.status, 'answer', t.answer, 'error', t.error)
       from tutor t where t.id = t_id),
    jsonb_build_object('status', 'gone'))
$$;

revoke all on function public.tutor_new(uuid, int, text, jsonb) from public;
revoke all on function public.tutor_get(uuid) from public;
grant execute on function public.tutor_new(uuid, int, text, jsonb) to anon, authenticated;
grant execute on function public.tutor_get(uuid) to anon, authenticated;

/* 청소: 학생이 쓴 질문은 오래 들고 있지 않는다 (처리기가 하루 한 번 부른다) */
create or replace function public.purge_old_tutor(keep_hours int default 48)
returns int
language plpgsql security definer set search_path = public as $$
declare n int;
begin
  delete from tutor where created_at < now() - make_interval(hours => keep_hours);
  get diagnostics n = row_count;
  return n;
end;
$$;
revoke all on function public.purge_old_tutor(int) from public, anon, authenticated;
grant execute on function public.purge_old_tutor(int) to service_role;

-- 확인
select tutor_per_ip from limits where id = 1;
