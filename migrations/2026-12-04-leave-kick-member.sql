-- 12. 참여자 '챌린지 나가기' · 리더 '참여자 내보내기'
-- ─────────────────────────────────────────────────────────────
-- 참여자 한 사람이 챌린지를 떠날 때(본인 나가기 / 리더가 내보내기) 그 사람의
--   study_members 행 + 이 챌린지 안의 본인 기록(completions, study_recordings, study_photos,
--   study_feedbacks)을 한 번에 지운다.
-- 기록 표와 참여 표를 따로 지우면 중간에 실패했을 때 '참여자는 없는데 기록은 남는' 상태가 되므로,
-- 두 경우 모두 SECURITY DEFINER 함수 하나에서 처리해 원자적으로 끝낸다.
-- Storage 파일은 경로만 돌려주고(앱이 파일을 지운다) 실제 삭제는 앱이 Storage API 로 한다.
--
-- 권한 규칙
--   · 참여자 본인만 나갈 수 있다. 리더는 자기 챌린지에서 나갈 수 없다(리더는 '챌린지 삭제').
--   · 리더는 자기 챌린지의 참여자만 내보낼 수 있다. 자기 자신·다른 챌린지 참여자는 불가.
--   · 두 함수 모두 auth.uid() 로 사람을 확인하므로 남의 이름으로 부를 수 없다.
-- ─────────────────────────────────────────────────────────────

-- 12-1. 챌린지의 리더 id (RLS 재귀 없이 확인)
create or replace function public.study_leader_id(p_study_id uuid)
returns uuid
language sql
security definer
set search_path = public
as $$
  select leader_id from public.studies where id = p_study_id;
$$;

grant execute on function public.study_leader_id(uuid) to authenticated;

-- 12-2. 참여자 본인 나가기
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
  if not exists (
    select 1 from public.study_members m
    where m.study_id = p_study_id and m.user_id = v_uid
  ) then
    return jsonb_build_object('ok', false, 'error', '이미 이 챌린지의 참여자가 아니에요.');
  end if;

  -- 지울 파일 경로를 먼저 모아 둔다(행을 지우면 경로를 다시 찾을 수 없다).
  select coalesce(array_agg(r.storage_path), '{}') into v_rec
  from public.study_recordings r
  where r.study_id = p_study_id and r.user_id = v_uid and r.storage_path is not null;

  select coalesce(array_agg(p.storage_path), '{}') into v_ph
  from public.study_photos p
  where p.study_id = p_study_id and p.user_id = v_uid and p.storage_path is not null;

  delete from public.completions
  where study_id = p_study_id and user_id = v_uid;
  get diagnostics v_comp = row_count;

  -- 이 챌린지 안의 기록만 지운다. 다른 챌린지의 같은 사람 기록은 그대로 남는다.
  delete from public.study_recordings where study_id = p_study_id and user_id = v_uid;
  delete from public.study_photos     where study_id = p_study_id and user_id = v_uid;
  delete from public.study_feedbacks
  where study_id = p_study_id and (recipient_id = v_uid or sender_id = v_uid);
  get diagnostics v_fb = row_count;

  delete from public.study_members
  where study_id = p_study_id and user_id = v_uid;

  return jsonb_build_object(
    'ok', true, 'name', v_name,
    'recordings', to_jsonb(v_rec), 'photos', to_jsonb(v_ph),
    'completions', v_comp, 'feedbacks', v_fb);
end;
$$;

-- 12-3. 리더의 참여자 내보내기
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
  if not exists (
    select 1 from public.study_members m
    where m.study_id = p_study_id and m.user_id = p_user_id
  ) then
    return jsonb_build_object('ok', false, 'error', '이미 이 챌린지의 참여자가 아니에요.');
  end if;

  select coalesce(array_agg(r.storage_path), '{}') into v_rec
  from public.study_recordings r
  where r.study_id = p_study_id and r.user_id = p_user_id and r.storage_path is not null;

  select coalesce(array_agg(p.storage_path), '{}') into v_ph
  from public.study_photos p
  where p.study_id = p_study_id and p.user_id = p_user_id and p.storage_path is not null;

  delete from public.completions
  where study_id = p_study_id and user_id = p_user_id;
  get diagnostics v_comp = row_count;

  delete from public.study_recordings where study_id = p_study_id and user_id = p_user_id;
  delete from public.study_photos     where study_id = p_study_id and user_id = p_user_id;
  delete from public.study_feedbacks
  where study_id = p_study_id and (recipient_id = p_user_id or sender_id = p_user_id);
  get diagnostics v_fb = row_count;

  delete from public.study_members
  where study_id = p_study_id and user_id = p_user_id;

  return jsonb_build_object(
    'ok', true, 'name', v_name,
    'recordings', to_jsonb(v_rec), 'photos', to_jsonb(v_ph),
    'completions', v_comp, 'feedbacks', v_fb);
end;
$$;

-- 함수는 로그인한 사람만 부를 수 있다(anon 에게 열어 두지 않는다).
revoke all on function public.leave_study(uuid) from public;
revoke all on function public.kick_study_member(uuid, uuid) from public;
grant execute on function public.leave_study(uuid) to authenticated;
grant execute on function public.kick_study_member(uuid, uuid) to authenticated;

-- 12-4. RLS도 같은 규칙으로 맞춰 둔다.
--     앱은 위 함수만 쓰지만, REST 를 직접 부르는 경우에도 규칙이 같게 지켜지도록 한다.
--     · 참여자 본인은 자기 행을 지울 수 있다. 단 리더는 자기 행을 지워 나갈 수 없다.
drop policy if exists "members_delete_self" on public.study_members;
create policy "members_delete_self" on public.study_members
  for delete to authenticated
  using (user_id = auth.uid() and not public.is_study_leader(study_id));

--     · 리더는 자기 챌린지의 참여자 행을 지울 수 있다(자기 자신 제외).
drop policy if exists "members_delete_leader" on public.study_members;
create policy "members_delete_leader" on public.study_members
  for delete to authenticated
  using (public.is_study_leader(study_id) and user_id <> public.study_leader_id(study_id));

--     · 받은 피드백은 받는 사람이 스스로 지울 수 있다(나가기 전 정리용, 읽음 표시와 같은 범위).
drop policy if exists "feedbacks_delete_own" on public.study_feedbacks;
create policy "feedbacks_delete_own" on public.study_feedbacks
  for delete to authenticated
  using (recipient_id = auth.uid());

-- 스키마 캐시 갱신
notify pgrst, 'reload schema';
