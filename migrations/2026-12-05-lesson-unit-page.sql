-- 9-1. 진행 단위에 '쪽' 추가 (2026-12-05)
--    책을 함께 읽을 때 페이지 수로 진도를 센다('30쪽' 완료). 기존 값(강·회차·챕터·일차)은 그대로.
--    CHECK 제약만 넓히므로 기존 행은 손대지 않는다.
alter table public.studies drop constraint if exists studies_lesson_unit_chk;
alter table public.studies add constraint studies_lesson_unit_chk
  check (lesson_unit in ('강','회차','챕터','일차','쪽'));

notify pgrst, 'reload schema';
