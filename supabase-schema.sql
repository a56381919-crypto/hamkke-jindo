-- 함께진도 (Hamkke Jindo) Supabase Schema
-- Run this in Supabase SQL Editor

-- 1. Profiles (닉네임/이름)
create table if not exists public.profiles (
  id uuid primary key references auth.users(id) on delete cascade,
  display_name text not null,
  prefs jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default now()
);

alter table public.profiles enable row level security;

drop policy if exists "profiles_select_all" on public.profiles;
create policy "profiles_select_all" on public.profiles
  for select to authenticated using (true);

drop policy if exists "profiles_insert_own" on public.profiles;
create policy "profiles_insert_own" on public.profiles
  for insert to authenticated with check (auth.uid() = id);

drop policy if exists "profiles_update_own" on public.profiles;
create policy "profiles_update_own" on public.profiles
  for update to authenticated using (auth.uid() = id);

-- 2. Studies (스터디 그룹)
create table if not exists public.studies (
  id uuid primary key default gen_random_uuid(),
  name text not null,
  book text not null default '교재 미정',
  start_date date not null,
  end_date date not null,
  total_lessons int not null check (total_lessons > 0),
  leader_id uuid not null references auth.users(id) on delete cascade,
  invite_code text unique not null,
  weeks jsonb not null default '[]'::jsonb,
  created_at timestamptz not null default now()
);

-- 3. Study Members (참여자)
create table if not exists public.study_members (
  study_id uuid not null references public.studies(id) on delete cascade,
  user_id uuid not null references auth.users(id) on delete cascade,
  joined_at timestamptz not null default now(),
  primary key (study_id, user_id)
);

-- 4. Completions (강의 완료 및 소감)
create table if not exists public.completions (
  study_id uuid not null references public.studies(id) on delete cascade,
  user_id uuid not null references auth.users(id) on delete cascade,
  lesson_num int not null check (lesson_num > 0),
  done_date date not null,
  note text not null default '',
  created_at timestamptz not null default now(),
  primary key (study_id, user_id, lesson_num)
);

-- Enable RLS
alter table public.studies enable row level security;
alter table public.study_members enable row level security;
alter table public.completions enable row level security;

-- Helper: check membership or leadership without RLS recursion
create or replace function public.is_study_member(p_study_id uuid)
returns boolean
language sql
security definer
set search_path = public
as $$
  select exists (
    select 1 from public.study_members
    where study_id = p_study_id and user_id = auth.uid()
  );
$$;

create or replace function public.is_study_leader_or_member(p_study_id uuid)
returns boolean
language sql
security definer
set search_path = public
as $$
  select exists (
    select 1 from public.studies where id = p_study_id and leader_id = auth.uid()
  ) or exists (
    select 1 from public.study_members where study_id = p_study_id and user_id = auth.uid()
  );
$$;

-- Studies policies
drop policy if exists "studies_select_member" on public.studies;
create policy "studies_select_member" on public.studies
  for select to authenticated
  using (leader_id = auth.uid() or public.is_study_member(id));

drop policy if exists "studies_insert_leader" on public.studies;
create policy "studies_insert_leader" on public.studies
  for insert to authenticated
  with check (leader_id = auth.uid());

drop policy if exists "studies_update_leader" on public.studies;
create policy "studies_update_leader" on public.studies
  for update to authenticated
  using (leader_id = auth.uid());

-- 스터디 삭제: 스터디를 만든 리더만 가능. study_members / completions / study_feedbacks 는
-- study_id 가 studies(id) 를 ON DELETE CASCADE 로 참조하므로 함께 삭제된다.
drop policy if exists "studies_delete_leader" on public.studies;
create policy "studies_delete_leader" on public.studies
  for delete to authenticated
  using (leader_id = auth.uid());

-- Study members policies
drop policy if exists "members_select_same_study" on public.study_members;
create policy "members_select_same_study" on public.study_members
  for select to authenticated
  using (user_id = auth.uid() or public.is_study_leader_or_member(study_id));

drop policy if exists "members_insert_self" on public.study_members;
create policy "members_insert_self" on public.study_members
  for insert to authenticated
  with check (user_id = auth.uid());

drop policy if exists "members_delete_self" on public.study_members;
create policy "members_delete_self" on public.study_members
  for delete to authenticated
  using (user_id = auth.uid());

-- Completions policies
drop policy if exists "completions_select_member" on public.completions;
create policy "completions_select_member" on public.completions
  for select to authenticated
  using (public.is_study_leader_or_member(study_id));

drop policy if exists "completions_insert_own" on public.completions;
create policy "completions_insert_own" on public.completions
  for insert to authenticated
  with check (user_id = auth.uid() and public.is_study_member(study_id));

drop policy if exists "completions_update_own" on public.completions;
create policy "completions_update_own" on public.completions
  for update to authenticated
  using (user_id = auth.uid());

drop policy if exists "completions_delete_own" on public.completions;
create policy "completions_delete_own" on public.completions
  for delete to authenticated
  using (user_id = auth.uid());

-- RPC: Join study by invite code
create or replace function public.join_study_by_code(p_code text)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  v_study public.studies%rowtype;
begin
  if auth.uid() is null then
    raise exception '로그인이 필요해요.';
  end if;

  select * into v_study
  from public.studies
  where upper(invite_code) = upper(trim(p_code))
  limit 1;

  if v_study.id is null then
    return jsonb_build_object('ok', false, 'error', '초대 코드를 찾을 수 없어요.');
  end if;

  insert into public.study_members (study_id, user_id)
  values (v_study.id, auth.uid())
  on conflict (study_id, user_id) do nothing;

  return jsonb_build_object('ok', true, 'study_id', v_study.id, 'name', v_study.name);
end;
$$;

-- 5. Study Feedbacks (스터디 매니저/교사 → 참여자 피드백)
create table if not exists public.study_feedbacks (
  id uuid primary key default gen_random_uuid(),
  study_id uuid not null references public.studies(id) on delete cascade,
  sender_id uuid not null references auth.users(id) on delete cascade,
  recipient_id uuid not null references auth.users(id) on delete cascade,
  week_num int check (week_num is null or week_num > 0),
  content text not null check (length(btrim(content)) > 0),
  is_read boolean not null default false,
  created_at timestamptz not null default now()
);

create index if not exists study_feedbacks_recipient_idx on public.study_feedbacks (recipient_id, created_at desc);
create index if not exists study_feedbacks_study_idx on public.study_feedbacks (study_id, created_at desc);

alter table public.study_feedbacks enable row level security;

-- Helper: 리더(스터디 매니저) 여부를 RLS 재귀 없이 확인
create or replace function public.is_study_leader(p_study_id uuid)
returns boolean
language sql
security definer
set search_path = public
as $$
  select exists (
    select 1 from public.studies where id = p_study_id and leader_id = auth.uid()
  );
$$;

-- Helper: 특정 사용자가 그 스터디의 참여자인지 확인
create or replace function public.is_study_participant(p_study_id uuid, p_user_id uuid)
returns boolean
language sql
security definer
set search_path = public
as $$
  select exists (
    select 1 from public.study_members where study_id = p_study_id and user_id = p_user_id
  );
$$;

drop policy if exists "feedbacks_select_own" on public.study_feedbacks;
create policy "feedbacks_select_own" on public.study_feedbacks
  for select to authenticated
  using (recipient_id = auth.uid() or public.is_study_leader(study_id));

drop policy if exists "feedbacks_insert_leader" on public.study_feedbacks;
create policy "feedbacks_insert_leader" on public.study_feedbacks
  for insert to authenticated
  with check (
    sender_id = auth.uid()
    and public.is_study_leader(study_id)
    and public.is_study_participant(study_id, recipient_id)
  );

drop policy if exists "feedbacks_update_read" on public.study_feedbacks;
create policy "feedbacks_update_read" on public.study_feedbacks
  for update to authenticated
  using (recipient_id = auth.uid())
  with check (recipient_id = auth.uid());

drop policy if exists "feedbacks_delete_leader" on public.study_feedbacks;
create policy "feedbacks_delete_leader" on public.study_feedbacks
  for delete to authenticated
  using (public.is_study_leader(study_id));

-- New tables need explicit grants for the API role (RLS alone is not enough)
grant select, insert, delete on public.study_feedbacks to authenticated;
grant update (is_read) on public.study_feedbacks to authenticated;

-- 스터디 삭제(리더)에 필요한 DELETE 권한. RLS 정책만으로는 부족하다.
grant select, insert, update, delete on public.studies to authenticated;
grant select, insert, delete on public.study_members to authenticated;
grant select, insert, update, delete on public.completions to authenticated;

-- 6. Study Recordings (읽기 녹음)
--    오디오 파일은 Storage 버킷 study-recordings 에 {study_id}/{user_id}/{filename} 규칙으로 저장한다.
insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('study-recordings','study-recordings', false, 52428800,
  array['audio/mp4','audio/x-m4a','audio/m4a','audio/mpeg','audio/mp3','audio/aac','audio/webm','audio/ogg','audio/wav','audio/x-wav','audio/wave','audio/3gpp','audio/amr','audio/opus','video/mp4','video/webm','application/octet-stream'])
on conflict (id) do update
  set public = false, file_size_limit = excluded.file_size_limit, allowed_mime_types = excluded.allowed_mime_types;

create or replace function public.rec_path_study(p_name text)
returns uuid language sql immutable as $$
  select case when split_part(p_name,'/',1) ~ '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$'
              then split_part(p_name,'/',1)::uuid end;
$$;

create or replace function public.rec_path_user(p_name text)
returns uuid language sql immutable as $$
  select case when split_part(p_name,'/',2) ~ '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$'
              then split_part(p_name,'/',2)::uuid end;
$$;

drop policy if exists "recordings_insert_own_folder" on storage.objects;
create policy "recordings_insert_own_folder" on storage.objects
  for insert to authenticated
  with check (
    bucket_id = 'study-recordings'
    and public.rec_path_user(name) = auth.uid()
    and public.is_study_leader_or_member(public.rec_path_study(name))
  );

drop policy if exists "recordings_select_owner_or_leader" on storage.objects;
create policy "recordings_select_owner_or_leader" on storage.objects
  for select to authenticated
  using (
    bucket_id = 'study-recordings'
    and (public.rec_path_user(name) = auth.uid() or public.is_study_leader(public.rec_path_study(name)))
  );

drop policy if exists "recordings_delete_owner_or_leader" on storage.objects;
create policy "recordings_delete_owner_or_leader" on storage.objects
  for delete to authenticated
  using (
    bucket_id = 'study-recordings'
    and (public.rec_path_user(name) = auth.uid() or public.is_study_leader(public.rec_path_study(name)))
  );

create table if not exists public.study_recordings (
  id uuid primary key default gen_random_uuid(),
  study_id uuid not null references public.studies(id) on delete cascade,
  user_id uuid not null references auth.users(id) on delete cascade,
  week_num int check (week_num is null or week_num > 0),
  title text not null default '',
  storage_path text,
  duration_sec int not null default 0,
  file_size bigint not null default 0,
  is_checked boolean not null default false,
  cleared_at timestamptz,
  created_at timestamptz not null default now()
);

create index if not exists study_recordings_study_idx on public.study_recordings (study_id, created_at desc);
create index if not exists study_recordings_user_idx on public.study_recordings (user_id, created_at desc);

alter table public.study_recordings enable row level security;

drop policy if exists "recordings_select_own_or_class" on public.study_recordings;
create policy "recordings_select_own_or_class" on public.study_recordings
  for select to authenticated
  using (user_id = auth.uid() or public.is_study_leader_or_member(study_id));

drop policy if exists "recordings_insert_own" on public.study_recordings;
create policy "recordings_insert_own" on public.study_recordings
  for insert to authenticated
  with check (user_id = auth.uid() and public.is_study_leader_or_member(study_id));

drop policy if exists "recordings_update_by_leader" on public.study_recordings;
create policy "recordings_update_by_leader" on public.study_recordings
  for update to authenticated
  using (public.is_study_leader(study_id))
  with check (public.is_study_leader(study_id));

drop policy if exists "recordings_delete_own_or_leader" on public.study_recordings;
create policy "recordings_delete_own_or_leader" on public.study_recordings
  for delete to authenticated
  using (user_id = auth.uid() or public.is_study_leader(study_id));

grant all on table public.study_recordings to authenticated;
grant select, insert, update, delete on storage.objects to authenticated;

-- 7. 스터디 기능 켜고 끄기 + 📷 사진 인증 (Photo verification)
--    study_photos 의 사진 파일은 Storage 버킷 study-photos 에 {study_id}/{user_id}/{filename} 규칙으로 저장한다.

-- 7-1. 스터디별 기능 스위치 (기존 스터디는 녹음 켜짐 / 사진 꺼짐으로 시작)
alter table public.studies add column if not exists enable_recording boolean not null default true;
alter table public.studies add column if not exists enable_photo boolean not null default false;

-- 리더가 스위치를 바꿀 수 있도록 UPDATE 정책/권한 확인
drop policy if exists "studies_update_leader" on public.studies;
create policy "studies_update_leader" on public.studies
  for update to authenticated
  using (leader_id = auth.uid())
  with check (leader_id = auth.uid());

grant select, insert, update, delete on public.studies to authenticated;

-- 7-2. Storage 버킷 study-photos (비공개, 10MB, 이미지)
insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('study-photos','study-photos', false, 10485760,
  array['image/jpeg','image/png','image/webp','image/heic','image/heif'])
on conflict (id) do update
  set public = false, file_size_limit = excluded.file_size_limit, allowed_mime_types = excluded.allowed_mime_types;

create or replace function public.ph_path_study(p_name text)
returns uuid language sql immutable as $$
  select case when split_part(p_name,'/',1) ~ '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$'
              then split_part(p_name,'/',1)::uuid end;
$$;

create or replace function public.ph_path_user(p_name text)
returns uuid language sql immutable as $$
  select case when split_part(p_name,'/',2) ~ '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$'
              then split_part(p_name,'/',2)::uuid end;
$$;

drop policy if exists "photos_insert_own_folder" on storage.objects;
create policy "photos_insert_own_folder" on storage.objects
  for insert to authenticated
  with check (
    bucket_id = 'study-photos'
    and public.ph_path_user(name) = auth.uid()
    and public.is_study_member(public.ph_path_study(name))
  );

drop policy if exists "photos_select_owner_or_leader" on storage.objects;
create policy "photos_select_owner_or_leader" on storage.objects
  for select to authenticated
  using (
    bucket_id = 'study-photos'
    and (public.ph_path_user(name) = auth.uid() or public.is_study_leader(public.ph_path_study(name)))
  );

drop policy if exists "photos_delete_owner_or_leader" on storage.objects;
create policy "photos_delete_owner_or_leader" on storage.objects
  for delete to authenticated
  using (
    bucket_id = 'study-photos'
    and (public.ph_path_user(name) = auth.uid() or public.is_study_leader(public.ph_path_study(name)))
  );

-- 7-3. 사진 인증 기록 테이블
create table if not exists public.study_photos (
  id uuid primary key default gen_random_uuid(),
  study_id uuid not null references public.studies(id) on delete cascade,
  user_id uuid not null references auth.users(id) on delete cascade,
  week_num int check (week_num is null or week_num > 0),
  caption text not null default '',
  storage_path text,
  file_size bigint not null default 0,
  is_checked boolean not null default false,
  cleared_at timestamptz,
  created_at timestamptz not null default now()
);

create index if not exists study_photos_study_idx on public.study_photos (study_id, created_at desc);
create index if not exists study_photos_user_idx on public.study_photos (user_id, created_at desc);

alter table public.study_photos enable row level security;

drop policy if exists "photos_select_own_or_class" on public.study_photos;
create policy "photos_select_own_or_class" on public.study_photos
  for select to authenticated
  using (user_id = auth.uid() or public.is_study_leader_or_member(study_id));

drop policy if exists "photos_insert_own" on public.study_photos;
create policy "photos_insert_own" on public.study_photos
  for insert to authenticated
  with check (user_id = auth.uid() and public.is_study_leader_or_member(study_id));

drop policy if exists "photos_update_by_leader" on public.study_photos;
create policy "photos_update_by_leader" on public.study_photos
  for update to authenticated
  using (public.is_study_leader(study_id))
  with check (public.is_study_leader(study_id));

drop policy if exists "photos_delete_own_or_leader" on public.study_photos;
create policy "photos_delete_own_or_leader" on public.study_photos
  for delete to authenticated
  using (user_id = auth.uid() or public.is_study_leader(study_id));

grant all on table public.study_photos to authenticated;

-- 8. 진도(학습 계획) 변경 권한
--    챌린지마다 '리더가 정한 진도 고정'(기본) / '참여자 스스로 진도 변경 가능' 중에 고른다.
--    기존 챌린지는 모두 '리더 고정'(false)으로 시작한다.
alter table public.studies add column if not exists allow_member_plan boolean not null default false;

--    참여자가 스스로 정한 진도는 그 참여자의 study_members 행에만 저장한다.
--    null 이면 리더가 정한 studies.weeks 를 그대로 따른다.
--    이렇게 두면 참여자 A가 고친 진도가 참여자 B나 리더의 계획을 건드리지 않는다.
alter table public.study_members add column if not exists plan_weeks jsonb;

-- Helper: 그 챌린지가 참여자 진도 변경을 허용하는지 (RLS 재귀 없이 확인)
create or replace function public.study_allows_member_plan(p_study_id uuid)
returns boolean
language sql
security definer
set search_path = public
as $$
  select coalesce((select allow_member_plan from public.studies where id = p_study_id), false);
$$;

grant execute on function public.study_allows_member_plan(uuid) to authenticated;

-- 참여자는 '자기 행'의 plan_weeks 만, 그리고 리더가 허용한 챌린지에서만 바꿀 수 있다.
drop policy if exists "members_update_own_plan" on public.study_members;
create policy "members_update_own_plan" on public.study_members
  for update to authenticated
  using (user_id = auth.uid() and public.study_allows_member_plan(study_id))
  with check (user_id = auth.uid() and public.study_allows_member_plan(study_id));

-- 칸 권한도 plan_weeks 하나로 좁힌다(참여자가 남의 진도·참여 기록을 고칠 수 없게).
revoke update on public.study_members from authenticated;
grant update (plan_weeks) on public.study_members to authenticated;

-- 9. 진행 단위 (강 / 회차 / 챕터 / 일차 / 쪽)
--    챌린지마다 '3강' 대신 '3회차·3챕터·3일차·3쪽'으로 보여 준다. 기존 챌린지는 '강'.
--    '쪽'은 책을 함께 읽을 때 페이지 수로 진도를 센다(2026-12-05 추가).
alter table public.studies add column if not exists lesson_unit text not null default '강';

alter table public.studies drop constraint if exists studies_lesson_unit_chk;
alter table public.studies add constraint studies_lesson_unit_chk
  check (lesson_unit in ('강','회차','챕터','일차','쪽'));

-- 10. 📢 공지사항
--    챌린지마다 리더가 한 개의 공지를 올려 두고, 참여자 모두가 상세 화면 위에서 본다.
--    공지는 studies 행의 컬럼 두 개로 충분하다(공지 하나, 덮어쓰기).
--    · notice            : 공지 본문. 비어 있으면(null 또는 공백) 공지 없음으로 본다.
--    · notice_updated_at : 마지막으로 공지를 올리거나 고친 시각. 비우면 null.
alter table public.studies add column if not exists notice text;
alter table public.studies add column if not exists notice_updated_at timestamptz;

-- 앱 입력칸은 1000자까지 받는다. API 로 직접 넣는 경우까지 막아 둔다.
alter table public.studies drop constraint if exists studies_notice_len_chk;
alter table public.studies add constraint studies_notice_len_chk
  check (notice is null or char_length(notice) <= 1000);

-- 쓰기 규칙(실DB 확인):
--   studies 의 UPDATE 정책(studies_update_leader)이 using/with check 모두 leader_id = auth.uid() 이므로
--   리더가 아닌 사람의 PATCH 는 RLS 에서 0행으로 걸러진다. 읽기는 studies_select_member 가
--   리더·참여자 모두에게 열어 주므로 공지도 함께 보인다. 그래서 정책은 그대로 두고,
--   컬럼 단위(공지)로도 한 번 더 막는 가드 트리거를 둔다. RLS 설정이 느슨해져도 공지는 리더만 쓴다.
--   같은 트리거에서 notice_updated_at 을 서버 시각으로 채워, 앱이 시각을 따로 보내지 않아도 되게 한다.
create or replace function public.studies_notice_guard()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
declare
  v_changed boolean;
begin
  if tg_op = 'INSERT' then
    -- 새 챌린지를 만들면서 공지를 함께 넣는 경우(API)에도 수정 시각을 남긴다.
    -- INSERT 권한은 studies_insert_leader(leader_id = auth.uid())가 이미 맡는다.
    v_changed := coalesce(new.notice, '') <> '';
  else
    v_changed := new.notice is distinct from old.notice;
    if v_changed and auth.uid() is distinct from old.leader_id then
      raise exception '공지사항은 리더만 바꿀 수 있어요.'
        using errcode = 'insufficient_privilege';
    end if;
  end if;
  if v_changed then
    -- 공백·줄바꿈만 남은 공지는 '공지 없음'과 같게 본다(앱의 비우기와 같은 판정).
    new.notice_updated_at := case
      when regexp_replace(coalesce(new.notice, ''), '[[:space:]]', '', 'g') = '' then null
      else now()
    end;
  end if;
  return new;
end;
$$;

drop trigger if exists studies_notice_guard on public.studies;
create trigger studies_notice_guard
  before insert or update on public.studies
  for each row execute function public.studies_notice_guard();

-- 새 컬럼을 PostgREST 스키마 캐시에 알린다.
notify pgrst, 'reload schema';

-- ============================================================
-- 11. 전체 수량 상한 — 진행 단위에 따라 다르다
--     · 강·회차·챕터·일차: 1~500 (index.html MAX_N=500)
--     · 쪽: 1~2,000 (index.html PAGE_MAX=2000, limitOfU())
--     앱 입력칸도 같은 상한을 쓰고 저장 전에 한 번 더 자른다.
--     API로 직접 넣는 경우까지 막도록 DB에서도 검사한다.
--     · 새 행(INSERT), '전체 수를 바꾸는' UPDATE, '진행 단위를 바꾸는' UPDATE를 검사한다.
--       (쪽 2,000짜리를 강으로 바꾸면 500 상한을 넘기 때문)
--     · 예전에 상한을 넘는 값이 든 행(예: 푸른사자와니니 100,000,000)이 있어도
--       공지·이름 같은 다른 칸은 그대로 저장되고, 리더가 전체 수를 상한 이하로
--       고치면 통과한다. (CHECK 제약 + NOT VALID 는 그 행의 다른 칸 수정까지 막아 쓰지 않는다.)
-- ============================================================
create or replace function public.studies_total_lessons_limit()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
declare
  lim int;
begin
  lim := case when new.lesson_unit = '쪽' then 2000 else 500 end;
  if tg_op = 'INSERT'
     or new.total_lessons is distinct from old.total_lessons
     or new.lesson_unit is distinct from old.lesson_unit then
    if new.total_lessons is null or new.total_lessons < 1 or new.total_lessons > lim then
      raise exception '%는 1~%까지만 넣을 수 있어요. (받은 값: %)',
        case when new.lesson_unit = '쪽' then '전체 쪽 수' else '전체 횟수' end,
        lim, new.total_lessons
        using errcode = 'check_violation';
    end if;
  end if;
  return new;
end $$;

drop trigger if exists studies_total_lessons_limit on public.studies;
create trigger studies_total_lessons_limit
  before insert or update on public.studies
  for each row execute function public.studies_total_lessons_limit();

notify pgrst, 'reload schema';

-- ============================================================
-- 12. 참여자 '챌린지 나가기' · 리더 '참여자 내보내기'
--     참여자 한 사람이 챌린지를 떠날 때(본인 나가기 / 리더가 내보내기) 그 사람의
--     study_members 행 + 이 챌린지 안의 본인 기록(completions, study_recordings,
--     study_photos, study_feedbacks)을 함수 하나에서 원자적으로 지운다.
--     Storage 파일은 경로만 돌려주고 앱이 Storage API 로 지운다.
--     실제 적용본: migrations/2026-12-04-leave-kick-member.sql
-- ============================================================
create or replace function public.study_leader_id(p_study_id uuid)
returns uuid
language sql
security definer
set search_path = public
as $$
  select leader_id from public.studies where id = p_study_id;
$$;

grant execute on function public.study_leader_id(uuid) to authenticated;

create or replace function public.leave_study(p_study_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  v_uid  uuid := auth.uid();
  v_lead uuid;
  v_name text;
  v_rec  text[] := '{}';
  v_ph   text[] := '{}';
  v_comp int := 0;
  v_fb   int := 0;
begin
  if v_uid is null then
    raise exception '로그인이 필요해요.' using errcode = 'insufficient_privilege';
  end if;

  select s.leader_id, s.name into v_lead, v_name
  from public.studies s where s.id = p_study_id;

  if v_lead is null then
    return jsonb_build_object('ok', false, 'error', '챌린지를 찾을 수 없어요.');
  end if;
  if v_lead = v_uid then
    return jsonb_build_object('ok', false, 'error', '리더는 이 챌린지에서 나갈 수 없어요. 챌린지를 정리하려면 삭제해 주세요.');
  end if;
  if not exists (select 1 from public.study_members m
                 where m.study_id = p_study_id and m.user_id = v_uid) then
    return jsonb_build_object('ok', false, 'error', '이미 이 챌린지의 참여자가 아니에요.');
  end if;

  select coalesce(array_agg(r.storage_path), '{}') into v_rec
  from public.study_recordings r
  where r.study_id = p_study_id and r.user_id = v_uid and r.storage_path is not null;

  select coalesce(array_agg(p.storage_path), '{}') into v_ph
  from public.study_photos p
  where p.study_id = p_study_id and p.user_id = v_uid and p.storage_path is not null;

  delete from public.completions where study_id = p_study_id and user_id = v_uid;
  get diagnostics v_comp = row_count;

  delete from public.study_recordings where study_id = p_study_id and user_id = v_uid;
  delete from public.study_photos     where study_id = p_study_id and user_id = v_uid;
  delete from public.study_feedbacks
  where study_id = p_study_id and (recipient_id = v_uid or sender_id = v_uid);
  get diagnostics v_fb = row_count;

  delete from public.study_members where study_id = p_study_id and user_id = v_uid;

  return jsonb_build_object(
    'ok', true, 'name', v_name,
    'recordings', to_jsonb(v_rec), 'photos', to_jsonb(v_ph),
    'completions', v_comp, 'feedbacks', v_fb);
end;
$$;

create or replace function public.kick_study_member(p_study_id uuid, p_user_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  v_uid  uuid := auth.uid();
  v_lead uuid;
  v_name text;
  v_rec  text[] := '{}';
  v_ph   text[] := '{}';
  v_comp int := 0;
  v_fb   int := 0;
begin
  if v_uid is null then
    raise exception '로그인이 필요해요.' using errcode = 'insufficient_privilege';
  end if;

  select s.leader_id, s.name into v_lead, v_name
  from public.studies s where s.id = p_study_id;

  if v_lead is null then
    return jsonb_build_object('ok', false, 'error', '챌린지를 찾을 수 없어요.');
  end if;
  if v_lead <> v_uid then
    return jsonb_build_object('ok', false, 'error', '리더만 참여자를 내보낼 수 있어요.');
  end if;
  if p_user_id is null then
    return jsonb_build_object('ok', false, 'error', '내보낼 참여자를 찾을 수 없어요.');
  end if;
  if p_user_id = v_lead then
    return jsonb_build_object('ok', false, 'error', '리더는 자기 자신을 내보낼 수 없어요.');
  end if;
  if not exists (select 1 from public.study_members m
                 where m.study_id = p_study_id and m.user_id = p_user_id) then
    return jsonb_build_object('ok', false, 'error', '이미 이 챌린지의 참여자가 아니에요.');
  end if;

  select coalesce(array_agg(r.storage_path), '{}') into v_rec
  from public.study_recordings r
  where r.study_id = p_study_id and r.user_id = p_user_id and r.storage_path is not null;

  select coalesce(array_agg(p.storage_path), '{}') into v_ph
  from public.study_photos p
  where p.study_id = p_study_id and p.user_id = p_user_id and p.storage_path is not null;

  delete from public.completions where study_id = p_study_id and user_id = p_user_id;
  get diagnostics v_comp = row_count;

  delete from public.study_recordings where study_id = p_study_id and user_id = p_user_id;
  delete from public.study_photos     where study_id = p_study_id and user_id = p_user_id;
  delete from public.study_feedbacks
  where study_id = p_study_id and (recipient_id = p_user_id or sender_id = p_user_id);
  get diagnostics v_fb = row_count;

  delete from public.study_members where study_id = p_study_id and user_id = p_user_id;

  return jsonb_build_object(
    'ok', true, 'name', v_name,
    'recordings', to_jsonb(v_rec), 'photos', to_jsonb(v_ph),
    'completions', v_comp, 'feedbacks', v_fb);
end;
$$;

revoke all on function public.leave_study(uuid) from public;
revoke all on function public.kick_study_member(uuid, uuid) from public;
grant execute on function public.leave_study(uuid) to authenticated;
grant execute on function public.kick_study_member(uuid, uuid) to authenticated;

-- RLS 도 같은 규칙으로 맞춘다.
drop policy if exists "members_delete_self" on public.study_members;
create policy "members_delete_self" on public.study_members
  for delete to authenticated
  using (user_id = auth.uid() and not public.is_study_leader(study_id));

drop policy if exists "members_delete_leader" on public.study_members;
create policy "members_delete_leader" on public.study_members
  for delete to authenticated
  using (public.is_study_leader(study_id) and user_id <> public.study_leader_id(study_id));

drop policy if exists "feedbacks_delete_own" on public.study_feedbacks;
create policy "feedbacks_delete_own" on public.study_feedbacks
  for delete to authenticated
  using (recipient_id = auth.uid());

notify pgrst, 'reload schema';
