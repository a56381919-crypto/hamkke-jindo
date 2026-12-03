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
grant update (plan_weeks) on public.study_members to authenticated;

notify pgrst, 'reload schema';
