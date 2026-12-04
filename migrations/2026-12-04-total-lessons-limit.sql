-- 11. 전체 수량(강의·회차·챕터·일차) 상한 500
--    앱 입력칸은 1~500만 받고, 저장 전에 한 번 더 자른다(index.html MAX_N=500).
--    API로 직접 넣는 경우까지 막도록 DB에도 같은 상한을 둔다.
--
--    2026-12-04: 처음엔 1,000으로 두었으나 사용자 요청으로 500으로 낮췄다.
--      적용 전 실DB studies.total_lessons 최댓값 60 — 넘는 행이 없어 그대로 낮춰도
--      기존 챌린지는 모두 통과한다.
--
--    왜 CHECK 제약이 아니라 트리거인가:
--    예전에 실DB에 total_lessons = 100,000,000 인 행('푸른사자와니니')이 있어
--    보통 CHECK 제약은 추가할 수 없고, NOT VALID 로 걸면 그 행의 *다른 칸*(공지 등)을
--    고칠 때도 새 행이 검사에 걸려 저장이 실패한다.
--    그래서 '새로 넣을 때'와 '전체 수를 바꿀 때'만 검사한다.
--    → 공지·이름 같은 다른 칸은 지금도 저장되고, 리더가 전체 수를 500 이하로 고치면 통과한다.
create or replace function public.studies_total_lessons_limit()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
begin
  if tg_op = 'INSERT' or new.total_lessons is distinct from old.total_lessons then
    if new.total_lessons is null or new.total_lessons < 1 or new.total_lessons > 500 then
      raise exception '전체 횟수는 1~500까지만 넣을 수 있어요. (받은 값: %)', new.total_lessons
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
