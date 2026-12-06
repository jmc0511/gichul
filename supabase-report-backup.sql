-- 신고된 시험지를 신고 시점에 통째로 백업한다.
-- Supabase 대시보드 > SQL Editor 에 붙여넣고 Run 한 번.
--
-- 왜: 신고 24건 중 9건(37.5%)이 시험지가 지워진 채 남아 있었고, 그 9건은 **하나도 안 고쳐졌다**
-- (6건은 처리 중 포기 'stale', 3건은 손도 못 댐). 학생이 신고해 놓고 시험지를 지우면
-- 처리기가 고칠 대상을 못 찾아 그냥 버리는 구조였다.
--
-- reports.question 에 '문제 하나'는 이미 백업돼 있었지만, 제목·과목·나머지 문항이 없어
-- 고친 결과를 되돌려 놓을 자리가 없었다. 시험지 전체를 같이 남긴다.

alter table public.reports add column if not exists exam_backup jsonb;

/* 문제 신고. 2026-12-06: 신고 시점의 시험지를 통째로 백업한다(삭제돼도 고칠 수 있게) */
create or replace function public.report_question(exam uuid, idx int, reason text, note text default null)
returns boolean
language plpgsql security definer set search_path = public as $$
#variable_conflict use_variable
declare ip text := client_ip(); q jsonb; bk jsonb; n int;
begin
  select e.questions -> idx into q from exams e where e.id = exam;
  if q is null then return false; end if;

  select count(*) into n from reports r where r.client_ip = ip and r.created_at > now() - interval '1 day';
  if n >= 30 then raise exception 'limit_report' using errcode = 'P0001'; end if;

  -- 되살리는 데 필요한 칸만. created_at 은 되살릴 때 새로 받는다
  select jsonb_build_object('id', e.id, 'title', e.title, 'subject', e.subject,
                            'kind', e.kind, 'questions', e.questions, 'sections', e.sections)
    into bk from exams e where e.id = exam;

  insert into reports (exam_id, q_index, question, reason, note, client_ip, exam_backup)
  values (exam, idx, q, left(reason, 40), nullif(left(coalesce(note, ''), 500), ''), ip, bk);
  return true;
end;
$$;
revoke all on function public.report_question(uuid, int, text, text) from public;
grant execute on function public.report_question(uuid, int, text, text) to anon, authenticated;

-- 확인
select count(*) as 신고, count(exam_backup) as 백업있음 from public.reports;
