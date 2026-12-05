-- 동시 처리 수를 DB 에서 바꾼다.
-- Supabase 대시보드 > SQL Editor 에 붙여넣고 Run 한 번.
--
-- 지금까지는 docker-compose.yml 의 MAX_PARALLEL 이라, 바꾸려면 나스에서 프로젝트를 멈추고
-- 다시 빌드해야 했다(실행 중에는 YAML 이 읽기 전용이다). 서비스를 내리지 않고 못 바꾸는 값은
-- 사실상 못 바꾸는 값이다. 다른 한도와 같은 자리로 옮긴다.
--
-- 3 -> 5 로 올리는 근거: 12-03 에 32건이 몰려 **최대 13분**을 줄 서서 기다렸다.
-- 같은 자료로 두 건을 동시에 돌려 재 봤을 때 초당 출력이 68/69/70자로 차이가 없었고
-- (나스 CPU·RAM 이 놀고 있다), 처리기가 하는 일은 거의 전부 Claude 응답을 기다리는 것이다.

alter table public.limits add column if not exists max_parallel int not null default 3;
update public.limits set max_parallel = 5 where id = 1;

-- 확인
select max_parallel, member_daily, per_ip_daily, total_daily from public.limits where id = 1;
