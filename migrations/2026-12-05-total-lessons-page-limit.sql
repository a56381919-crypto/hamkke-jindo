-- 13. 전체 수량 상한을 진행 단위에 맞춰 나눈다 (2026-12-05)
--     · 강·회차·챕터·일차: 1~500 (그대로)
--     · 쪽: 책 한 권을 페이지로 세므로 1~2,000
--     앱 입력칸도 같은 상한을 쓴다(index.html: MAX_N=500, PAGE_MAX=2000, limitOfU()).
--     API로 직접 넣는 경우까지 막도록 DB에서도 같은 상한을 검사한다.
--
--     검사 시점은 지난번과 같다: INSERT, total_lessons가 바뀌는 UPDATE.
--     여기에 하나 더해 lesson_unit이 바뀌는 UPDATE도 검사한다 —
--     쪽 2,000짜리를 '강'으로 바꾸면 500 상한을 넘기 때문이다(앱에서도 먼저 막는다).
--     · 예전에 상한을 넘는 값이 든 행(예: 푸른사자와니니 100,000,000)이 있어도
--       공지·이름 같은 다른 칸은 그대로 저장된다. 리더가 전체 수를 상한 이하로 고치면 통과한다.
--       (CHECK 제약 + NOT VALID는 그 행의 다른 칸 수정까지 막아 쓰지 않는다.)
--     · 지금 실DB의 챌린지 4개는 모두 상한 안(10~60)이라 이 마이그레이션으로 바뀌는 행은 없다.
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
