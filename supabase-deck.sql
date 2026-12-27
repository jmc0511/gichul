-- 쓰기 연습(덱): 내 자료에 있는 한자·낱말을 전부 뽑아 두고, 매일 몇 개씩 손으로 써서 외운다.
-- Supabase 대시보드 > SQL Editor 에 붙여넣고 Run 한 번.
--
-- 왜 표를 새로 만들지 않나
--   덱은 결국 '쓰기 문항 1000개짜리 시험지'다. requests·exams 에 종류만 하나 더하면
--   목록·삭제·공유·14일 청소·요청 한도·실시간 알림이 손대지 않고 그대로 돈다 (supabase-kinds.sql 과 같은 수).
--   문항도 기존 '직접 쓰기'(type=short, write=char) 모양 그대로라 손글씨 입력과 채점이 그대로 쓰인다.
--
-- 진도만 따로다. 오답노트(user_data.wrongs)에 넣지 않는 이유:
--   오답노트는 300문항까지만 들고 있는데 덱 하나가 1000자다. 넣으면 진짜 오답이 밀려 나간다.
--   그래서 덱 진도는 user_data.decks 에 따로 둔다. 오답노트는 건드리지 않는다.

-- 1) 종류에 'deck' 을 더한다
alter table public.requests drop constraint if exists requests_kind_check;
alter table public.requests add constraint requests_kind_check
  check (kind in ('exam', 'summary', 'explain', 'past', 'deck'));

alter table public.exams drop constraint if exists exams_kind_check;
alter table public.exams add constraint exams_kind_check
  check (kind in ('exam', 'summary', 'explain', 'past', 'deck'));

-- 2) 덱 진도 (로그인한 사람만. 기기에도 그대로 남아서 로그인 안 해도 쓸 수 있다)
--    모양: { "<덱 id>": { "per": 10, "day": "2026-12-28", "done": 7,
--                        "it": { "火": {"s":1,"d":1767...}, ... } } }
--    s = 단계(0 틀림 → 1 → 2 → 3 졸업), d = 다음에 나올 시각(ms)
alter table public.user_data add column if not exists decks jsonb not null default '{}'::jsonb;

alter table public.user_data drop constraint if exists user_data_decks_size;
alter table public.user_data add constraint user_data_decks_size check (pg_column_size(decks) < 4000000);

-- 3) 아침 복습 알림에 덱도 센다.
--    지금까지는 오답노트만 셌다. 덱만 쓰는 사람은 알림을 못 받았다.
--    (supabase-review-push.sql 의 함수를 덮어쓴다. 반환 열은 그대로라 처리기는 손댈 것이 없다)
create or replace function public.review_push_targets()
returns table (device text, platform text, due int)
language sql security definer set search_path = public as $$
  select d.device, d.platform, (c.due + k.due)::int
  from push_devices d
  join user_data u on u.user_id = d.user_id
  cross join lateral (
    -- 오답노트: 복습할 날이 된 문항
    select count(*)::int as due
    from jsonb_array_elements(u.wrongs) w
    where (w ->> 'due') is null
       or (w ->> 'due')::numeric <= extract(epoch from now()) * 1000
  ) c
  cross join lateral (
    -- 덱: 아직 안 본 글자 + 다시 쓸 날이 된 글자. 덱마다 '하루 분량'까지만 센다
    select coalesce(sum(least(per, unseen + ready)), 0)::int as due
    from (
      select
        greatest(coalesce((deck.value ->> 'per')::int, 10), 1) as per,
        -- 안 본 것: 덱 전체 문항 수에서 진도에 올라온 글자 수를 뺀다
        greatest(coalesce(e.n, 0) - coalesce(jsonb_array_length(jsonb_path_query_array(deck.value -> 'it', '$.*')), 0), 0) as unseen,
        coalesce((
          select count(*) from jsonb_each(coalesce(deck.value -> 'it', '{}'::jsonb)) it
          where (it.value ->> 'd') is null
             or (it.value ->> 'd')::numeric <= extract(epoch from now()) * 1000
        ), 0) as ready
      from jsonb_each(coalesce(u.decks, '{}'::jsonb)) deck
      left join lateral (
        select jsonb_array_length(x.questions) as n
        from exams x where x.id::text = deck.key and x.kind = 'deck'
      ) e on true
      where e.n is not null
    ) q
  ) k
  where d.user_id is not null
    and d.review_on
    and (c.due + k.due) > 0
    and (d.review_sent_at is null or d.review_sent_at < now() - interval '20 hours')
$$;

revoke all on function public.review_push_targets() from public, anon, authenticated;

-- 4) 확인
select 'kind' as 항목, pg_get_constraintdef(oid) as 값 from pg_constraint where conname = 'exams_kind_check'
union all
select 'decks 칸', (select case when count(*) = 1 then '있음' else '없음' end
                    from information_schema.columns
                    where table_schema = 'public' and table_name = 'user_data' and column_name = 'decks');
