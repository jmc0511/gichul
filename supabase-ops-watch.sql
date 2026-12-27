-- 사이트 감시.
--
-- 2026-12-18 에 Netlify 가 사이트를 404 로 떨어뜨렸는데 아무도 몰랐고, 12-27 까지
-- 아흐레 동안 요청이 한 건도 없었다. 처리기도 DB 도 멀쩡했으니 어디서도 티가 안 났다.
-- 그래서 처리기가 5분마다 사이트를 직접 열어 보고, 안 열리면 관리자 폰으로 알린다.
--
-- 감시를 DB(pg_cron)가 아니라 처리기에 둔 이유: 알림을 보내려면 Edge Function 열쇠가
-- 필요한데 그건 처리기 환경변수에만 있다. DB 에 열쇠 사본을 더 만들지 않는 쪽을 골랐다.
-- 대신 처리기 자신이 죽으면 이 장치는 아무 말도 못 한다 — 그건 못 덮는다.
--
-- 상태를 메모리가 아니라 표에 두는 이유: 처리기는 매일 밤 자동 배포로 재시작된다.
-- 메모리에 두면 재시작마다 실패 횟수가 0 이 되어, 계속 죽어 있어도 경보가 안 뜬다.

create table if not exists public.ops_watch (
  id            int primary key default 1 check (id = 1),
  enabled       boolean     not null default true,
  url           text        not null default 'https://gichul.site/',
  must_contain  text        not null default '기추리',   -- 200 인데 엉뚱한 페이지인 경우까지 잡는다
  fail_limit    int         not null default 2,          -- 연속 몇 번 실패해야 경보를 띄우나
  state         text        not null default 'up' check (state in ('up','down')),
  fails         int         not null default 0,
  since         timestamptz,                             -- 지금 상태가 된 시각
  last_check    timestamptz,
  last_status   int,
  last_note     text
);

insert into public.ops_watch (id) values (1) on conflict (id) do nothing;

-- 아무도 직접 못 본다. 처리기는 service key 라 RLS 를 지나간다.
alter table public.ops_watch enable row level security;
revoke all on table public.ops_watch from anon, authenticated;

-- 보낸 경보 기록. 같은 말을 몇 번 보냈는지 나중에 확인할 수 있어야 한다.
create table if not exists public.ops_alert_log (
  id         bigserial primary key,
  created_at timestamptz not null default now(),
  title      text not null,
  body       text not null,
  sent       int,
  total      int
);
alter table public.ops_alert_log enable row level security;
revoke all on table public.ops_alert_log from anon, authenticated;

-- 관리 페이지에서 볼 수 있게.
create or replace function public.admin_ops_watch()
returns json language plpgsql stable security definer set search_path = public as $$
declare res json;
begin
  if auth.uid() is null or not exists (select 1 from admins where user_id = auth.uid()) then
    raise exception 'not_admin' using errcode = 'P0001';
  end if;
  select json_build_object(
    'watch', (select row_to_json(w) from ops_watch w where id = 1),
    'alerts', (select coalesce(json_agg(a order by a.created_at desc), '[]')
               from (select created_at, title, body, sent, total
                     from ops_alert_log order by created_at desc limit 20) a)
  ) into res;
  return res;
end; $$;
revoke all on function public.admin_ops_watch() from public;
grant execute on function public.admin_ops_watch() to authenticated;
