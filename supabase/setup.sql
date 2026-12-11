-- ════════════════════════════════════════════════════════════════
-- AIV&JYP 가상 과학관 · 조회수와 '점검 중' 표시를 위한 Supabase 설정
-- ────────────────────────────────────────────────────────────────
-- 사용법: Supabase 대시보드 > SQL Editor > New query 에 이 파일 전체를
--         붙여 넣고 Run 을 누릅니다. 여러 번 실행해도 안전합니다.
-- 하는 일: 표 2개와 함수 2개를 만듭니다. 기존 exhibits(전시물) 표는 건드리지 않습니다.
-- ════════════════════════════════════════════════════════════════

-- 1) 과학관 상태: 누적 방문 수, 점검 중 여부, 안내 문구 (한 줄만 존재)
create table if not exists public.museum_state (
  id          int     primary key default 1 check (id = 1),
  visits      bigint  not null default 0,
  maintenance boolean not null default false,
  message     text    not null default ''
);
insert into public.museum_state (id) values (1) on conflict (id) do nothing;

-- 2) 선생님 비밀번호의 해시 (한 줄만 존재)
--    처음 값은 index.html 의 TEACHER_PW_HASH 와 같습니다.
--    이미 값이 있으면 덮어쓰지 않으므로, 비밀번호를 바꿀 때는 맨 아래 안내를 따르세요.
create table if not exists public.museum_admin (
  id      int  primary key default 1 check (id = 1),
  pw_hash text not null
);
insert into public.museum_admin (id, pw_hash)
values (1, '7e0d3438b07ef1802ff789d694a3c363c3b87ce4f21012e12a3aca6e4aaacd7c')
on conflict (id) do nothing;

-- 3) 방문자는 두 표를 직접 읽거나 고칠 수 없고, 아래 함수로만 접근합니다.
alter table public.museum_state enable row level security;
alter table public.museum_admin enable row level security;
revoke all on table public.museum_state from anon, authenticated;
revoke all on table public.museum_admin from anon, authenticated;

-- 4) 상태 조회. p_count 가 true 면 방문 수를 1 올린 뒤 알려 줍니다.
create or replace function public.museum_status(p_count boolean default false)
returns json
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  s public.museum_state;
begin
  if p_count then
    update public.museum_state set visits = visits + 1 where id = 1;
  end if;
  select * into s from public.museum_state where id = 1;
  return json_build_object('visits', s.visits, 'maintenance', s.maintenance, 'message', s.message);
end;
$$;

-- 5) 점검 중 표시 켜기/끄기. 선생님 비밀번호가 맞을 때만 바뀌고, 틀리면 null 을 돌려줍니다.
create or replace function public.museum_set_maintenance(p_pw text, p_on boolean, p_msg text default '')
returns json
language plpgsql
security definer
set search_path = public, pg_temp
as $$
begin
  if not exists (
    select 1 from public.museum_admin
    where id = 1
      and pw_hash = encode(sha256(convert_to('aivjyp-museum:' || coalesce(p_pw, ''), 'UTF8')), 'hex')
  ) then
    return null;
  end if;
  update public.museum_state
     set maintenance = coalesce(p_on, false),
         message     = left(coalesce(p_msg, ''), 200)
   where id = 1;
  return public.museum_status(false);
end;
$$;

revoke all on function public.museum_status(boolean) from public;
revoke all on function public.museum_set_maintenance(text, boolean, text) from public;
grant execute on function public.museum_status(boolean) to anon, authenticated;
grant execute on function public.museum_set_maintenance(text, boolean, text) to anon, authenticated;

-- 6) 새로 만든 함수를 바로 쓸 수 있게 알림
notify pgrst, 'reload schema';

-- ────────────────────────────────────────────────────────────────
-- 선생님 비밀번호를 바꿀 때: tools/make-hash.html 에서 새 해시를 만든 뒤
-- 아래 문장의 따옴표 안에 넣어 실행하세요. (index.html 의 TEACHER_PW_HASH 도 같은 값으로)
--   update public.museum_admin set pw_hash = '여기에_새_해시' where id = 1;
-- 방문 수를 0으로 되돌릴 때:
--   update public.museum_state set visits = 0 where id = 1;
-- ────────────────────────────────────────────────────────────────
