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
