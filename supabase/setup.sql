-- ════════════════════════════════════════════════════════════════
-- AIV&JYP 가상 과학관 · Supabase 설정 (전시물 + 조회수 + '점검 중' 표시)
-- ────────────────────────────────────────────────────────────────
-- 사용법: Supabase 대시보드 > SQL Editor > New query 에 이 파일 전체를
--         붙여 넣고 Run 을 누릅니다. 여러 번 실행해도 안전하고,
--         이미 들어 있는 전시물은 지워지지 않습니다.
-- 하는 일: 표 3개(전시물, 과학관 상태, 선생님 비밀번호)와 함수 2개를 만듭니다.
-- ════════════════════════════════════════════════════════════════

-- 0) 전시물. 전시관 1은 slot 1~13, 전시관 2는 slot 101~113 을 씁니다.
create table if not exists public.exhibits (
  slot        int    primary key check (slot between 1 and 199),
  title       text   check (char_length(title) <= 100),
  author      text   check (char_length(author) <= 60),
  description text   check (char_length(description) <= 2000),
  image       text   check (char_length(image) <= 4000000),   -- 사진(글자로 바꾼 것), 약 3MB까지
  pw          text   check (char_length(pw) <= 60),            -- 학생이 정한 삭제 비밀번호의 변환값
  ts          bigint
);

-- 누구나 전시물을 보고, 올리고, 고치고, 지울 수 있습니다. (학급 게시판 방식)
-- 삭제 비밀번호와 선생님 모드 확인은 과학관 화면에서 이루어집니다.
alter table public.exhibits enable row level security;
drop policy if exists "exhibits_select" on public.exhibits;
drop policy if exists "exhibits_insert" on public.exhibits;
drop policy if exists "exhibits_update" on public.exhibits;
drop policy if exists "exhibits_delete" on public.exhibits;
create policy "exhibits_select" on public.exhibits for select to anon, authenticated using (true);
create policy "exhibits_insert" on public.exhibits for insert to anon, authenticated with check (true);
create policy "exhibits_update" on public.exhibits for update to anon, authenticated using (true) with check (true);
create policy "exhibits_delete" on public.exhibits for delete to anon, authenticated using (true);
grant select, insert, update, delete on table public.exhibits to anon, authenticated;

-- 다른 사람이 올린 전시물이 새로고침 없이 바로 보이도록 실시간 알림에 등록
do $$
begin
  if exists (select 1 from pg_publication where pubname = 'supabase_realtime')
     and not exists (select 1 from pg_publication_tables
                     where pubname = 'supabase_realtime' and schemaname = 'public' and tablename = 'exhibits') then
    alter publication supabase_realtime add table public.exhibits;
  end if;
end $$;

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

-- 3) 방문자는 이 두 표를 직접 읽거나 고칠 수 없고, 아래 함수로만 접근합니다.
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
