-- =====================================================================
-- Class Clicker — достижения и эксклюзивные эффекты (SQL-миграция)
-- =====================================================================
-- Подготовлено и применено к рабочей базе 2026-12-23
-- (версия в supabase_migrations.schema_migrations: 20261223073801).
-- Файл оставлен как история миграции. Повторно не запускать.
--
-- Что делает миграция:
--   1. Создаёт таблицы achievements (каталог) и player_achievements
--      (полученные награды).
--   2. Заполняет каталог 8 достижениями. За три достижения даётся
--      эксклюзивный эффект: prism, aurora, crown. В таблицу effects они
--      НЕ добавляются, поэтому open_box не может их выдать: серверный
--      код ящиков не меняется.
--   3. Создаёт функции:
--        achievements_state()      — список достижений с прогрессом;
--        claim_achievement(aid)    — атомарная выдача награды;
--        achievement_value(...)    — внутренний помощник прогресса.
--   4. Добавляет в admin_wipe_extras() удаление полученных достижений.
--      Остальные существующие функции, таблицы и их права не меняются.
--
-- Безопасность:
--   * RLS включён на обеих новых таблицах, политик нет;
--   * прямые права на новые таблицы у PUBLIC, anon, authenticated
--     отозваны — доступ только через SECURITY DEFINER функции;
--   * у новых функций search_path = public, все объекты указаны со схемой;
--   * achievements_state() и claim_achievement() доступны только
--     authenticated (и служебным ролям), anon — нет;
--   * achievement_value() закрыта и для authenticated;
--   * claim_achievement() блокирует строку профиля (FOR UPDATE), проверяет
--     запрет, прогресс и вставляет запись в player_achievements с
--     ON CONFLICT DO NOTHING до начисления награды. Первичный ключ
--     (user_id, achievement_id) не даёт получить награду дважды.
--     Вся выдача идёт в одной транзакции: при ошибке всё откатывается.
--
-- Совместимость:
--   * награды-монеты добавляются только в profiles.coins (не в total);
--   * бутылки добавляются как обычно;
--   * эксклюзивный эффект кладётся в inventory как 'fx_' || fx;
--   * reset_me() и admin_reset() достижения и коллекцию не трогают;
--   * admin_wipe_extras() теперь также очищает player_achievements.
-- =====================================================================

begin;

-- ---------------------------------------------------------------------
-- 1. Новые таблицы
-- ---------------------------------------------------------------------

create table public.achievements (
  id text not null,
  name text not null,
  descr text not null,
  kind text not null,
  target integer not null,
  param integer,
  coins bigint not null default 0,
  bottles integer not null default 0,
  fx text,
  fx_name text,
  sort integer not null default 0,
  constraint achievements_pkey primary key (id),
  constraint achievements_kind_check check (kind in ('life_taps', 'boxes_opened', 'fx_count', 'fx_rarity')),
  constraint achievements_target_check check (target >= 1),
  constraint achievements_param_check check ((kind = 'fx_rarity') = (param is not null)),
  constraint achievements_coins_check check (coins >= 0),
  constraint achievements_bottles_check check (bottles >= 0),
  constraint achievements_fx_check check ((fx is null) = (fx_name is null)),
  constraint achievements_fx_format_check check (fx is null or fx ~ '^[a-z0-9_]{2,32}$'),
  constraint achievements_fx_uq unique (fx)
);

create table public.player_achievements (
  user_id uuid not null,
  achievement_id text not null,
  claimed_at timestamp with time zone not null default now(),
  constraint player_achievements_pkey primary key (user_id, achievement_id),
  constraint player_achievements_user_fkey foreign key (user_id)
    references public.profiles(id) on delete cascade,
  constraint player_achievements_ach_fkey foreign key (achievement_id)
    references public.achievements(id) on delete cascade
);

-- ---------------------------------------------------------------------
-- 2. RLS и права на таблицы
-- ---------------------------------------------------------------------
-- Политик нет: клиент читает и меняет данные только через RPC.
-- Явно отзываем права, которые Supabase выдаёт новым таблицам сам.
alter table public.achievements enable row level security;
alter table public.player_achievements enable row level security;

revoke all on table public.achievements from public, anon, authenticated;
revoke all on table public.player_achievements from public, anon, authenticated;

grant all on table public.achievements to service_role;
grant all on table public.player_achievements to service_role;

-- ---------------------------------------------------------------------
-- 3. Каталог достижений
-- ---------------------------------------------------------------------
-- Прогресс не хранится: он считается по profiles и inventory.
-- life_taps = всего нажатий, boxes_opened = открыто ящиков,
-- fx_count = число разных эффектов из ящиков (таблица effects),
-- fx_rarity = число разных эффектов нужной редкости из ящиков.
-- Эксклюзивные эффекты (fx) в effects не входят и прогресс не считают.
insert into public.achievements (id, name, descr, kind, target, param, coins, bottles, fx, fx_name, sort) values
  ('tap_100',      'Первые 100',          'Нажми на персонажа 100 раз',                'life_taps',    100,   null, 100, 0,  null,     null,     10),
  ('tap_1000',     'Тысяча нажатий',      'Нажми на персонажа 1 000 раз',              'life_taps',    1000,  null, 0,   5,  null,     null,     20),
  ('tap_10000',    'Десять тысяч',        'Нажми на персонажа 10 000 раз',             'life_taps',    10000, null, 0,   25, 'prism',  'Призма', 30),
  ('box_1',        'Первый ящик',         'Открой 1 ящик',                             'boxes_opened', 1,     null, 250, 0,  null,     null,     40),
  ('box_10',       'Коллекционер ящиков', 'Открой 10 ящиков',                          'boxes_opened', 10,    null, 0,   25, null,     null,     50),
  ('fx_3',         'Три эффекта',         'Собери 3 эффекта из ящиков',                'fx_count',     3,     null, 300, 0,  null,     null,     60),
  ('fx_legendary', 'Легенда',             'Получи эффект легендарной редкости из ящика', 'fx_rarity',  1,     3,    0,   15, 'aurora', 'Аврора', 70),
  ('fx_7',         'Полная коллекция',    'Собери все 7 эффектов из ящиков',           'fx_count',     7,     null, 500, 50, 'crown',  'Корона', 80)
on conflict (id) do nothing;

-- ---------------------------------------------------------------------
-- 4. Внутренний помощник прогресса
-- ---------------------------------------------------------------------
-- Закрыта для клиентов: вызывается только из функций ниже.
create or replace function public.achievement_value(uid uuid, kind text, param integer)
returns bigint
language sql
stable
security definer
set search_path to 'public'
as $function$
  select case kind
    when 'life_taps' then
      coalesce((select life_taps from public.profiles where id = uid), 0)
    when 'boxes_opened' then
      coalesce((select boxes_opened from public.profiles where id = uid), 0)
    when 'fx_count' then
      (select count(distinct e.id)
         from public.inventory i
         join public.effects e on i.item_id = 'fx_' || e.id
        where i.user_id = uid and i.qty > 0)
    when 'fx_rarity' then
      (select count(distinct e.id)
         from public.inventory i
         join public.effects e on i.item_id = 'fx_' || e.id
        where i.user_id = uid and i.qty > 0 and e.rarity = param)
    else 0
  end::bigint
$function$;

-- ---------------------------------------------------------------------
-- 5. Список достижений с прогрессом
-- ---------------------------------------------------------------------
create or replace function public.achievements_state()
returns json
language plpgsql
stable
security definer
set search_path to 'public'
as $function$
declare
  uid uuid := auth.uid();
begin
  if uid is null then raise exception 'not_authenticated'; end if;
  return json_build_object(
    'items', coalesce((
      select json_agg(json_build_object(
        'id', a.id,
        'name', a.name,
        'descr', a.descr,
        'kind', a.kind,
        'target', a.target,
        'param', a.param,
        'coins', a.coins,
        'bottles', a.bottles,
        'fx', a.fx,
        'fx_name', a.fx_name,
        'progress', least(public.achievement_value(uid, a.kind, a.param), a.target),
        'done', public.achievement_value(uid, a.kind, a.param) >= a.target,
        'claimed', exists(
          select 1 from public.player_achievements pa
           where pa.user_id = uid and pa.achievement_id = a.id
        )
      ) order by a.sort, a.id)
      from public.achievements a
    ), '[]'::json)
  );
end
$function$;

-- ---------------------------------------------------------------------
-- 6. Получение награды
-- ---------------------------------------------------------------------
create or replace function public.claim_achievement(aid text)
returns json
language plpgsql
security definer
set search_path to 'public'
as $function$
declare
  uid  uuid := auth.uid();
  p    public.profiles;
  a    public.achievements;
  prog bigint;
begin
  if uid is null then raise exception 'not_authenticated'; end if;

  -- Блокировка строки профиля: одновременные запросы одного игрока
  -- выполняются по очереди, а прогресс и награда видят одно состояние.
  select * into p from public.profiles where id = uid for update;
  if p.id is null then raise exception 'not_authenticated'; end if;
  if p.banned then
    return json_build_object('ok', false, 'reason', 'banned');
  end if;

  select * into a from public.achievements where id = aid;
  if a.id is null then
    return json_build_object('ok', false, 'reason', 'bad_achievement');
  end if;

  if exists(
    select 1 from public.player_achievements
     where user_id = uid and achievement_id = aid
  ) then
    return json_build_object('ok', false, 'reason', 'already_claimed');
  end if;

  prog := public.achievement_value(uid, a.kind, a.param);
  if prog < a.target then
    return json_build_object('ok', false, 'reason', 'not_completed', 'progress', prog);
  end if;

  -- Отметка о получении идёт первой. Первичный ключ и DO NOTHING
  -- защищают от повторной выдачи даже при гонке запросов.
  insert into public.player_achievements(user_id, achievement_id)
  values (uid, aid)
  on conflict (user_id, achievement_id) do nothing;
  if not found then
    return json_build_object('ok', false, 'reason', 'already_claimed');
  end if;

  -- Монеты идут только в coins, не в total (рейтинг не меняется).
  update public.profiles
     set coins = coins + a.coins,
         bottles = bottles + a.bottles
   where id = uid
  returning * into p;

  if a.fx is not null then
    insert into public.inventory(user_id, item_id, qty)
    values (uid, 'fx_' || a.fx, 1)
    on conflict (user_id, item_id) do update set qty = greatest(inventory.qty, 1);
  end if;

  return json_build_object(
    'ok', true,
    'profile', to_jsonb(p),
    'coins', a.coins,
    'bottles', a.bottles,
    'fx', a.fx,
    'fx_name', a.fx_name
  );
end
$function$;

-- ---------------------------------------------------------------------
-- 7. Изменение существующей функции очистки (только добавлена строка)
-- ---------------------------------------------------------------------
create or replace function public.admin_wipe_extras()
returns void
language plpgsql
security definer
set search_path to 'public'
as $function$
begin
  if not is_admin() then raise exception 'forbidden'; end if;
  update profiles set bottles=0, life_taps=0, fx=null, boxes_opened=0 where true;
  delete from inventory where true;
  delete from player_achievements where true;
end
$function$;

-- ---------------------------------------------------------------------
-- 8. Права на новые функции
-- ---------------------------------------------------------------------
-- Помощник закрыт от клиентов; RPC доступны только authenticated.
revoke all on function public.achievement_value(uuid, text, integer) from public, anon, authenticated;
grant execute on function public.achievement_value(uuid, text, integer) to postgres, service_role;

revoke all on function public.achievements_state() from public, anon, authenticated;
grant execute on function public.achievements_state() to postgres, authenticated, service_role;

revoke all on function public.claim_achievement(text) from public, anon, authenticated;
grant execute on function public.claim_achievement(text) to postgres, authenticated, service_role;

commit;
