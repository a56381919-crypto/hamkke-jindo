-- 9. 진행 단위 (강 / 회차 / 챕터 / 일차)
--    챌린지마다 '3강' 대신 '3회차·3챕터·3일차'로 보여 준다. 기존 챌린지는 '강'.
alter table public.studies add column if not exists lesson_unit text not null default '강';

alter table public.studies drop constraint if exists studies_lesson_unit_chk;
alter table public.studies add constraint studies_lesson_unit_chk
  check (lesson_unit in ('강','회차','챕터','일차'));

notify pgrst, 'reload schema';
