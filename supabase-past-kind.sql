-- 족보 정리: 네 번째 출력 종류.
-- Supabase 대시보드 > SQL Editor 에 붙여넣고 Run 한 번.
--
-- 지금까지 족보(지난 시험지)는 '출제 경향 참고'로만 쓰였다. 학생이 실제로 원하는 건
-- 흩어진 족보를 단원별로 모아 놓고, 어떤 문제가 해마다 반복되는지 보는 것이다.
-- 그래서 kind 에 'past' 를 더한다. 옛 앱이 보낸 세 가지는 그대로 받는다.

alter table public.requests drop constraint if exists requests_kind_check;
alter table public.requests add constraint requests_kind_check
  check (kind = any (array['exam', 'summary', 'explain', 'past']));

-- exams 에도 같은 규칙이 따로 있다. 여기를 빼먹으면 만들기는 다 해 놓고 저장할 때 터진다.
alter table public.exams drop constraint if exists exams_kind_check;
alter table public.exams add constraint exams_kind_check
  check (kind = any (array['exam', 'summary', 'explain', 'past']));

-- 확인
select conrelid::regclass::text as 표, pg_get_constraintdef(oid) as 지금_규칙
  from pg_constraint where conname in ('requests_kind_check', 'exams_kind_check');
