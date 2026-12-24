-- Zalupa Clicker 3.0: удаление персонажа c13
-- Применено к рабочей базе 24 декабря 2026 года.
-- Персонаж c13 не выпущен: картинки c13.jpg нет, игроки его не покупали.
-- Эта миграция убирает цену c13 из char_price(); теперь для c13 возвращается null.

create or replace function public.char_price(cid text)
returns bigint
language sql
immutable
as $function$
  select case cid
    when 'c1' then 0
    when 'c2' then 500
    when 'c3' then 2000
    when 'c4' then 5000
    when 'c7' then 80000
    when 'c8' then 15000
    when 'c9' then 40000
    when 'c10' then 60000
    when 'c11' then 100000
    when 'c12' then 150000
    else null
  end
$function$;
