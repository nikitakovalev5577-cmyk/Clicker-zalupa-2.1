-- =====================================================================
-- Zalupa Clicker 3.0 — колесо фортуны, подарки, автокликер, улучшения,
-- новые персонажи (SQL-миграция)
-- =====================================================================
-- Подготовлено 2026-12-23, применено к рабочей базе 24 декабря 2026 года
-- (версия в supabase_migrations.schema_migrations: 20261224030759).
-- Файл оставлен как история миграции. Повторно не запускать.
--
-- Что делает миграция:
--   1. Колесо фортуны: таблицы wheel_rewards (каталог наград с весами,
--      веса не отдаются клиенту) и wheel_spins (время последнего
--      вращения). RPC wheel_state() и spin_wheel(). Один бесплатный
--      спин в 24 часа, выдача награды и запись времени — в одной
--      транзакции с блокировкой профиля.
--   2. Подарки: таблица gifts (журнал подарков и уведомления).
--      RPC find_player(nick), send_gift(nick, bid, token),
--      gifts_state(), ack_gift(gid). Подарить можно только бустер из
--      своего инвентаря. Списание и выдача идут атомарно, строки
--      профилей блокируются в порядке id. Повтор запроса с тем же
--      token не списывает предмет второй раз (unique sender_id+token).
--   3. Автокликер: колонки profiles.auto_lvl и profiles.ac_at.
--      RPC buy_autoclicker() (за бутылки), upgrade_autoclicker()
--      (за монеты). Пассивные клики копятся на сервере функцией
--      settle_autoclicker(): её вызывают get_me() и sync_taps(),
--      поэтому офлайн-время учитывается при следующем входе. Начисление
--      ограничено временем турнира и не зависит от часов браузера.
--   4. Новые улучшения: profiles.bottle_lvl (больше бутылок за клики)
--      и profiles.boost_lvl (дольше действуют бустеры). RPC
--      buy_bottle_upgrade() и buy_boost_upgrade(). Цены — в монетах.
--   5. Персонажи: char_price() получает цены c8..c13 (новые) и
--      возвращает null для c5 и c6 (сняты с продажи). Уже купленные
--      c5/c6 остаются в owned и работают через set_char().
--   6. Старый бустер 'auto' переименован в «Авто-буст», чтобы не
--      путать его с новым улучшением «Автокликер».
--   7. reset_me()/admin_reset()/admin_wipe_extras() обновлены под новые
--      колонки и таблицы. Данные игроков, инвентарь, бутылки, монеты,
--      достижения, ящики, эффекты, рейтинг и турнир не сбрасываются.
--
-- Безопасность:
--   * RLS включён на новых таблицах, политик нет;
--   * прямые права на новые таблицы у PUBLIC, anon, authenticated
--     отозваны — доступ только через SECURITY DEFINER функции;
--   * новые RPC доступны только authenticated (и служебным ролям),
--     anon их вызвать не может;
--   * settle_autoclicker() закрыта и для authenticated;
--   * веса колеса клиенту не передаются;
--   * время колеса и офлайн-начисления считается по часам сервера.
-- =====================================================================

begin;

-- ---------------------------------------------------------------------
-- 1. Новые колонки профиля
-- ---------------------------------------------------------------------
alter table public.profiles
  add column if not exists auto_lvl integer not null default 0,
  add column if not exists ac_at timestamp with time zone,
  add column if not exists bottle_lvl integer not null default 0,
  add column if not exists boost_lvl integer not null default 0;

alter table public.profiles
  add constraint profiles_auto_lvl_check check (auto_lvl >= 0 and auto_lvl <= 50),
  add constraint profiles_bottle_lvl_check check (bottle_lvl >= 0 and bottle_lvl <= 20),
  add constraint profiles_boost_lvl_check check (boost_lvl >= 0 and boost_lvl <= 20);

-- ---------------------------------------------------------------------
-- 2. Новые таблицы
-- ---------------------------------------------------------------------
create table public.wheel_rewards (
  id text not null,
  label text not null,
  kind text not null,
  amount integer not null,
  item_id text,
  weight integer not null,
  rarity integer not null default 1,
  sort integer not null default 0,
  constraint wheel_rewards_pkey primary key (id),
  constraint wheel_rewards_kind_check check (kind in ('coins', 'bottles', 'booster')),
  constraint wheel_rewards_amount_check check (amount > 0),
  constraint wheel_rewards_weight_check check (weight > 0),
  constraint wheel_rewards_rarity_check check (rarity between 1 and 3),
  constraint wheel_rewards_item_check check ((kind = 'booster') = (item_id is not null)),
  constraint wheel_rewards_item_fkey foreign key (item_id) references public.boosters(id)
);

create table public.wheel_spins (
  user_id uuid not null,
  last_spin timestamp with time zone not null default now(),
  last_reward text,
  constraint wheel_spins_pkey primary key (user_id),
  constraint wheel_spins_user_fkey foreign key (user_id) references public.profiles(id) on delete cascade,
  constraint wheel_spins_reward_fkey foreign key (last_reward) references public.wheel_rewards(id) on delete set null
);

create table public.gifts (
  id bigserial not null,
  sender_id uuid not null,
  receiver_id uuid not null,
  item_id text not null,
  token text not null,
  seen boolean not null default false,
  created_at timestamp with time zone not null default now(),
  constraint gifts_pkey primary key (id),
  constraint gifts_sender_fkey foreign key (sender_id) references public.profiles(id) on delete cascade,
  constraint gifts_receiver_fkey foreign key (receiver_id) references public.profiles(id) on delete cascade,
  constraint gifts_item_fkey foreign key (item_id) references public.boosters(id),
  constraint gifts_token_check check (token ~ '^[A-Za-z0-9_-]{8,64}$'),
  constraint gifts_sender_token_uq unique (sender_id, token)
);

create index gifts_inbox_idx on public.gifts (receiver_id, id desc) where not seen;

-- ---------------------------------------------------------------------
-- 3. RLS и права на таблицы
-- ---------------------------------------------------------------------
alter table public.wheel_rewards enable row level security;
alter table public.wheel_spins enable row level security;
alter table public.gifts enable row level security;

revoke all on table public.wheel_rewards from public, anon, authenticated;
revoke all on table public.wheel_spins from public, anon, authenticated;
revoke all on table public.gifts from public, anon, authenticated;

grant all on table public.wheel_rewards to service_role;
grant all on table public.wheel_spins to service_role;
grant all on table public.gifts to service_role;
grant usage, select on sequence public.gifts_id_seq to service_role;

-- ---------------------------------------------------------------------
-- 4. Каталог наград колеса (веса — только на сервере)
-- ---------------------------------------------------------------------
-- Сумма весов = 100.
insert into public.wheel_rewards (id, label, kind, amount, item_id, weight, rarity, sort) values
  ('w_coins_50',   '50 монет',              'coins',   50,    null,   30, 1, 10),
  ('w_coins_150',  '150 монет',             'coins',   150,   null,   22, 1, 20),
  ('w_coins_500',  '500 монет',             'coins',   500,   null,   12, 2, 30),
  ('w_bot_2',      '2 бутылки',             'bottles', 2,     null,   12, 1, 40),
  ('w_bot_5',      '5 бутылок',             'bottles', 5,     null,   8,  2, 50),
  ('w_boost_x2',   'Бустер «x2 клики»',     'booster', 1,     'x2',   6,  2, 60),
  ('w_coins_2000', '2 000 монет',           'coins',   2000,  null,   3,  2, 70),
  ('w_boost_x3',   'Бустер «x3 клики»',     'booster', 1,     'x3',   3,  2, 80),
  ('w_bot_15',     '15 бутылок',            'bottles', 15,    null,   2,  3, 90),
  ('w_boost_mega', 'Мега-буст x7',          'booster', 1,     'mega', 1,  3, 100),
  ('w_jackpot',    'Джекпот: 10 000 монет', 'coins',   10000, null,   1,  3, 110)
on conflict (id) do nothing;

-- Старый бустер 'auto' — это бустер с пассивными кликами.
-- Новое улучшение «Автокликер» работает иначе, поэтому уточняем название.
update public.boosters set name = 'Авто-буст' where id = 'auto' and name = 'Автокликер';

-- ---------------------------------------------------------------------
-- 5. Персонажи: новые цены, c5 и c6 сняты с продажи
-- ---------------------------------------------------------------------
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
    when 'c13' then 250000
    else null
  end
$function$;

-- ---------------------------------------------------------------------
-- 6. Автокликер: серверный расчёт, в том числе за время отсутствия
-- ---------------------------------------------------------------------
-- Производительность: 0.5 клика/с на 1 уровне, +0.25 клика/с за уровень.
-- Цена покупки: 20 бутылок. Прокачка: 800 * 1.55^(уровень-1) монет.
create or replace function public.settle_autoclicker()
returns void
language plpgsql
security definer
set search_path to 'public'
as $function$
declare
  p     public.profiles;
  s     public.settings;
  t     timestamptz := clock_timestamp();
  upto  timestamptz;
  fromt timestamptz;
  rate  float8;
  n     int;
  bn    int;
begin
  select * into p from public.profiles where id = auth.uid() for update;
  if p.id is null then return; end if;
  select * into s from public.settings where id = 1;

  -- Турнир не идёт, игрок забанен или автокликера нет: просто сдвигаем
  -- точку отсчёта, чтобы время простоя не накопилось.
  if p.banned or p.auto_lvl <= 0 or p.ac_at is null
     or s.started_at is null or s.ends_at is null
     or t <= s.started_at or t >= s.ends_at then
    update public.profiles set ac_at = t where id = p.id;
    return;
  end if;

  fromt := greatest(p.ac_at, s.started_at);
  upto := least(t, s.ends_at);
  if upto <= fromt then
    if p.ac_at is distinct from fromt then
      update public.profiles set ac_at = fromt where id = p.id;
    end if;
    return;
  end if;

  rate := 0.5 + 0.25 * (p.auto_lvl - 1);
  n := floor(extract(epoch from upto - fromt) * rate)::int;
  if n <= 0 then
    if p.ac_at is distinct from fromt then
      update public.profiles set ac_at = fromt where id = p.id;
    end if;
    return;
  end if;

  -- Автокликер даёт монеты и очки, как обычные клики, и считает нажатия.
  -- Бутылки начисляются за каждые 100 нажатий с учётом bottle_lvl.
  bn := ((p.life_taps + n) / 100 - p.life_taps / 100) * (1 + p.bottle_lvl);

  update public.profiles
     set coins = coins + n * (1 + p.power_lvl),
         total = total + n * (1 + p.power_lvl),
         taps = taps + n,
         life_taps = life_taps + n,
         bottles = bottles + bn,
         ac_at = least(upto, fromt + make_interval(secs => n::float8 / rate))
   where id = p.id;
end
$function$;

-- ---------------------------------------------------------------------
-- 7. Покупка и прокачка автокликера
-- ---------------------------------------------------------------------
create or replace function public.buy_autoclicker()
returns public.profiles
language plpgsql
security definer
set search_path to 'public'
as $function$
declare p public.profiles; t timestamptz := clock_timestamp();
begin
  perform public.settle_autoclicker();
  select * into p from public.profiles where id = auth.uid() for update;
  if p.id is null or p.banned or not public.active_now() then return p; end if;
  if p.auto_lvl > 0 then return p; end if;
  if p.bottles >= 20 then
    update public.profiles
       set bottles = bottles - 20, auto_lvl = 1, ac_at = t
     where id = p.id returning * into p;
  end if;
  return p;
end
$function$;

create or replace function public.upgrade_autoclicker()
returns public.profiles
language plpgsql
security definer
set search_path to 'public'
as $function$
declare p public.profiles; c bigint;
begin
  perform public.settle_autoclicker();
  select * into p from public.profiles where id = auth.uid() for update;
  if p.id is null or p.banned or not public.active_now() then return p; end if;
  if p.auto_lvl < 1 or p.auto_lvl >= 50 then return p; end if;
  c := floor(800 * power(1.55::float8, p.auto_lvl - 1));
  if p.coins >= c then
    update public.profiles
       set coins = coins - c, auto_lvl = auto_lvl + 1
     where id = p.id returning * into p;
  end if;
  return p;
end
$function$;

-- ---------------------------------------------------------------------
-- 8. Новые обычные улучшения
-- ---------------------------------------------------------------------
-- «Бутылочный магнат»: +1 бутылка за каждые 100 нажатий за уровень.
-- Цена: 300 * 1.6^уровень монет, максимум 20 уровней.
create or replace function public.buy_bottle_upgrade()
returns public.profiles
language plpgsql
security definer
set search_path to 'public'
as $function$
declare p public.profiles; c bigint;
begin
  perform public.settle_autoclicker();
  select * into p from public.profiles where id = auth.uid() for update;
  if p.id is null or p.banned or not public.active_now() then return p; end if;
  if p.bottle_lvl >= 20 then return p; end if;
  c := floor(300 * power(1.6::float8, p.bottle_lvl));
  if p.coins >= c then
    update public.profiles
       set coins = coins - c, bottle_lvl = bottle_lvl + 1
     where id = p.id returning * into p;
  end if;
  return p;
end
$function$;

-- «Долгий буст»: +15% к длительности бустеров за уровень.
-- Цена: 500 * 1.7^уровень монет, максимум 20 уровней.
create or replace function public.buy_boost_upgrade()
returns public.profiles
language plpgsql
security definer
set search_path to 'public'
as $function$
declare p public.profiles; c bigint;
begin
  perform public.settle_autoclicker();
  select * into p from public.profiles where id = auth.uid() for update;
  if p.id is null or p.banned or not public.active_now() then return p; end if;
  if p.boost_lvl >= 20 then return p; end if;
  c := floor(500 * power(1.7::float8, p.boost_lvl));
  if p.coins >= c then
    update public.profiles
       set coins = coins - c, boost_lvl = boost_lvl + 1
     where id = p.id returning * into p;
  end if;
  return p;
end
$function$;

-- ---------------------------------------------------------------------
-- 9. существующие функции: подключаем автокликер и новые бонусы
-- ---------------------------------------------------------------------
create or replace function public.get_me()
returns public.profiles
language plpgsql
security definer
set search_path to 'public'
as $function$
declare p public.profiles;
begin
  perform public.settle_auto();
  perform public.settle_autoclicker();
  select * into p from public.profiles where id = auth.uid();
  return p;
end
$function$;

create or replace function public.sync_taps(n integer)
returns public.profiles
language plpgsql
security definer
set search_path to 'public'
as $function$
declare p public.profiles; ok int; earn bigint; t timestamptz; w0 timestamptz; frac float8 := 0; bn int;
begin
  perform public.settle_auto();
  perform public.settle_autoclicker();
  select * into p from public.profiles where id = auth.uid() for update;
  if p.id is null or p.banned or not public.active_now() then return p; end if;
  t := clock_timestamp();
  w0 := greatest(p.last_sync, t - interval '10 seconds');
  ok := greatest(0, least(n, floor(extract(epoch from t - w0) * 12)::int));
  if ok = 0 then return p; end if;
  if p.boost_mult > 1 and p.boost_until > w0 then
    frac := extract(epoch from least(t, p.boost_until) - w0) / extract(epoch from t - w0);
  end if;
  earn := round(ok::float8 * (1 + p.power_lvl) * (1 + (p.boost_mult - 1) * frac));
  bn := ((p.life_taps + ok) / 100 - p.life_taps / 100) * (1 + p.bottle_lvl);
  update public.profiles
     set coins = coins + earn, total = total + earn, taps = taps + ok,
         bottles = bottles + bn, life_taps = life_taps + ok, last_sync = t
   where id = p.id returning * into p;
  return p;
end
$function$;

create or replace function public.use_boost(bid text)
returns public.profiles
language plpgsql
security definer
set search_path to 'public'
as $function$
declare p public.profiles; b public.boosters; t timestamptz := clock_timestamp(); secs int;
begin
  perform public.settle_auto();
  perform public.settle_autoclicker();
  select * into p from public.profiles where id = auth.uid() for update;
  select * into b from public.boosters where id = bid;
  if p.id is null or b.id is null or p.banned or not public.active_now() or coalesce(p.boost_until > t, false) then return p; end if;
  update public.inventory set qty = qty - 1 where user_id = p.id and item_id = bid and qty > 0;
  if found then
    secs := floor(b.seconds * (1 + 0.15 * p.boost_lvl))::int;
    update public.profiles
       set boost_id = b.id, boost_mult = b.mult, boost_cps = b.cps, auto_at = t, last_sync = t,
           boost_until = least(t + make_interval(secs => secs), (select ends_at from public.settings where id = 1))
     where id = p.id returning * into p;
  end if;
  return p;
end
$function$;

create or replace function public.reset_me()
returns public.profiles
language plpgsql
security definer
set search_path to 'public'
as $function$
declare p public.profiles;
begin
  update public.profiles
     set coins = 0, total = 0, taps = 0, power_lvl = 0, owned = '{c1}', active = 'c1',
         bottle_lvl = 0, boost_lvl = 0, auto_lvl = 0, ac_at = clock_timestamp()
   where id = auth.uid() and not banned and public.active_now() returning * into p;
  if p.id is null then select * into p from public.profiles where id = auth.uid(); end if;
  return p;
end
$function$;

create or replace function public.admin_reset()
returns json
language plpgsql
security definer
set search_path to 'public'
as $function$
begin
  if not public.is_admin() then raise exception 'forbidden'; end if;
  update public.profiles
     set coins = 0, total = 0, taps = 0, power_lvl = 0, owned = '{c1}', active = 'c1',
         boost_id = null, boost_mult = 1, boost_cps = 0, boost_until = null,
         bottle_lvl = 0, boost_lvl = 0, auto_lvl = 0, ac_at = clock_timestamp()
   where true;
  update public.settings set started_at = null, ends_at = null where id = 1;
  return public.tournament();
end
$function$;

create or replace function public.admin_wipe_extras()
returns void
language plpgsql
security definer
set search_path to 'public'
as $function$
begin
  if not public.is_admin() then raise exception 'forbidden'; end if;
  update public.profiles
     set bottles = 0, life_taps = 0, fx = null, boxes_opened = 0,
         auto_lvl = 0, bottle_lvl = 0, boost_lvl = 0, ac_at = null
   where true;
  delete from public.inventory where true;
  delete from public.player_achievements where true;
  delete from public.gifts where true;
  delete from public.wheel_spins where true;
end
$function$;

-- ---------------------------------------------------------------------
-- 10. Колесо фортуны
-- ---------------------------------------------------------------------
create or replace function public.wheel_state()
returns json
language plpgsql
stable
security definer
set search_path to 'public'
as $function$
declare
  uid uuid := auth.uid();
  s public.wheel_spins;
  nxt timestamptz;
begin
  if uid is null then raise exception 'not_authenticated'; end if;
  select * into s from public.wheel_spins where user_id = uid;
  if s.user_id is not null then nxt := s.last_spin + interval '24 hours'; end if;
  return json_build_object(
    'rewards', coalesce((
      select json_agg(json_build_object(
        'id', r.id, 'label', r.label, 'kind', r.kind, 'amount', r.amount,
        'item_id', r.item_id, 'rarity', r.rarity, 'sort', r.sort
      ) order by r.sort, r.id)
      from public.wheel_rewards r
    ), '[]'::json),
    'can_spin', s.user_id is null or now() >= nxt,
    'next_at', nxt,
    'last_spin', s.last_spin,
    'last_reward', s.last_reward,
    'now', now()
  );
end
$function$;

create or replace function public.spin_wheel()
returns json
language plpgsql
security definer
set search_path to 'public'
as $function$
declare
  uid   uuid := auth.uid();
  p     public.profiles;
  s     public.wheel_spins;
  rw    public.wheel_rewards;
  t     timestamptz := now();
  total integer;
  r     float8;
begin
  if uid is null then raise exception 'not_authenticated'; end if;

  -- Блокировка профиля: одновременные вращения одного игрока идут по очереди.
  select * into p from public.profiles where id = uid for update;
  if p.id is null then raise exception 'not_authenticated'; end if;
  if p.banned then
    return json_build_object('ok', false, 'reason', 'banned');
  end if;

  select * into s from public.wheel_spins where user_id = uid;
  if s.user_id is not null and t < s.last_spin + interval '24 hours' then
    return json_build_object('ok', false, 'reason', 'cooldown',
      'next_at', s.last_spin + interval '24 hours', 'now', t);
  end if;

  select sum(weight) into total from public.wheel_rewards;
  if coalesce(total, 0) <= 0 then
    return json_build_object('ok', false, 'reason', 'no_rewards');
  end if;
  r := random() * total;
  select * into rw from (
    select w.*, sum(w.weight) over (order by w.sort, w.id) as cum
      from public.wheel_rewards w
  ) x where x.cum > r order by x.cum limit 1;
  if rw.id is null then
    return json_build_object('ok', false, 'reason', 'no_rewards');
  end if;

  if rw.kind = 'coins' then
    update public.profiles set coins = coins + rw.amount where id = uid returning * into p;
  elsif rw.kind = 'bottles' then
    update public.profiles set bottles = bottles + rw.amount where id = uid returning * into p;
  else
    insert into public.inventory(user_id, item_id, qty)
    values (uid, rw.item_id, rw.amount)
    on conflict (user_id, item_id) do update set qty = public.inventory.qty + rw.amount;
    select * into p from public.profiles where id = uid;
  end if;

  insert into public.wheel_spins(user_id, last_spin, last_reward)
  values (uid, t, rw.id)
  on conflict (user_id) do update
    set last_spin = excluded.last_spin, last_reward = excluded.last_reward;

  return json_build_object(
    'ok', true,
    'reward', json_build_object(
      'id', rw.id, 'label', rw.label, 'kind', rw.kind, 'amount', rw.amount,
      'item_id', rw.item_id, 'rarity', rw.rarity
    ),
    'profile', to_jsonb(p),
    'next_at', t + interval '24 hours',
    'now', t
  );
end
$function$;

-- ---------------------------------------------------------------------
-- 11. Подарки между игроками
-- ---------------------------------------------------------------------
create or replace function public.find_player(nick text)
returns json
language plpgsql
stable
security definer
set search_path to 'public'
as $function$
declare uid uuid := auth.uid(); r record;
begin
  if uid is null then raise exception 'not_authenticated'; end if;
  if nick is null or length(trim(nick)) < 3 then return null; end if;
  select nickname into r from public.profiles
   where lower(nickname) = lower(trim(nick)) and not banned
   limit 1;
  if r.nickname is null then return null; end if;
  return json_build_object('nickname', r.nickname);
end
$function$;

create or replace function public.send_gift(nick text, bid text, token text)
returns json
language plpgsql
security definer
set search_path to 'public'
as $function$
declare
  uid    uuid := auth.uid();
  p      public.profiles;
  b      public.boosters;
  rid    uuid;
  rnick  text;
  qleft  integer;
  gid    bigint;
begin
  if uid is null then raise exception 'not_authenticated'; end if;
  if token is null or token !~ '^[A-Za-z0-9_-]{8,64}$' then
    return json_build_object('ok', false, 'reason', 'bad_token');
  end if;

  -- Сначала блокируем отправителя: повтор с тем же token не пройдёт дважды.
  select * into p from public.profiles where id = uid for update;
  if p.id is null then raise exception 'not_authenticated'; end if;
  if p.banned then
    return json_build_object('ok', false, 'reason', 'banned');
  end if;

  if exists(select 1 from public.gifts g where g.sender_id = uid and g.token = send_gift.token) then
    return json_build_object('ok', true, 'duplicate', true, 'profile', to_jsonb(p));
  end if;

  select * into b from public.boosters where id = bid;
  if b.id is null then
    return json_build_object('ok', false, 'reason', 'bad_booster');
  end if;

  select id, nickname into rid, rnick from public.profiles
   where lower(nickname) = lower(trim(nick)) limit 1;
  if rid is null then
    return json_build_object('ok', false, 'reason', 'not_found');
  end if;
  if rid = uid then
    return json_build_object('ok', false, 'reason', 'self');
  end if;
  if exists(select 1 from public.profiles where id = rid and banned) then
    return json_build_object('ok', false, 'reason', 'receiver_banned');
  end if;

  -- Обе строки профилей в порядке id: взаимные подарки не дают дедлок.
  perform 1 from public.profiles where id in (uid, rid) order by id for update;

  update public.inventory set qty = qty - 1
   where user_id = uid and item_id = bid and qty > 0
  returning qty into qleft;
  if qleft is null then
    return json_build_object('ok', false, 'reason', 'no_item', 'profile', to_jsonb(p));
  end if;
  if qleft = 0 then
    delete from public.inventory where user_id = uid and item_id = bid and qty = 0;
  end if;

  insert into public.inventory(user_id, item_id, qty) values (rid, bid, 1)
  on conflict (user_id, item_id) do update set qty = public.inventory.qty + 1;

  insert into public.gifts(sender_id, receiver_id, item_id, token)
  values (uid, rid, bid, send_gift.token) returning id into gid;

  select * into p from public.profiles where id = uid;
  return json_build_object(
    'ok', true, 'duplicate', false, 'gift_id', gid,
    'to', rnick, 'booster_id', bid, 'booster_name', b.name,
    'profile', to_jsonb(p)
  );
exception when unique_violation then
  -- Гонка одинаковых token: первый запрос уже записал подарок.
  select * into p from public.profiles where id = uid;
  return json_build_object('ok', true, 'duplicate', true, 'profile', to_jsonb(p));
end
$function$;

create or replace function public.gifts_state()
returns json
language plpgsql
stable
security definer
set search_path to 'public'
as $function$
declare uid uuid := auth.uid();
begin
  if uid is null then raise exception 'not_authenticated'; end if;
  return json_build_object(
    'items', coalesce((
      select json_agg(json_build_object(
        'id', g.id, 'from', p.nickname, 'booster_id', g.item_id,
        'booster_name', b.name, 'created_at', g.created_at
      ) order by g.id desc)
      from public.gifts g
      join public.profiles p on p.id = g.sender_id
      join public.boosters b on b.id = g.item_id
      where g.receiver_id = uid and not g.seen
    ), '[]'::json)
  );
end
$function$;

create or replace function public.ack_gift(gid bigint)
returns json
language plpgsql
security definer
set search_path to 'public'
as $function$
declare uid uuid := auth.uid();
begin
  if uid is null then raise exception 'not_authenticated'; end if;
  update public.gifts set seen = true where id = gid and receiver_id = uid;
  return json_build_object('ok', found);
end
$function$;

-- ---------------------------------------------------------------------
-- 12. Права на новые функции
-- ---------------------------------------------------------------------
revoke all on function public.settle_autoclicker() from public, anon, authenticated;
grant execute on function public.settle_autoclicker() to postgres, service_role;

revoke all on function public.buy_autoclicker() from public, anon, authenticated;
grant execute on function public.buy_autoclicker() to postgres, authenticated, service_role;

revoke all on function public.upgrade_autoclicker() from public, anon, authenticated;
grant execute on function public.upgrade_autoclicker() to postgres, authenticated, service_role;

revoke all on function public.buy_bottle_upgrade() from public, anon, authenticated;
grant execute on function public.buy_bottle_upgrade() to postgres, authenticated, service_role;

revoke all on function public.buy_boost_upgrade() from public, anon, authenticated;
grant execute on function public.buy_boost_upgrade() to postgres, authenticated, service_role;

revoke all on function public.wheel_state() from public, anon, authenticated;
grant execute on function public.wheel_state() to postgres, authenticated, service_role;

revoke all on function public.spin_wheel() from public, anon, authenticated;
grant execute on function public.spin_wheel() to postgres, authenticated, service_role;

revoke all on function public.find_player(text) from public, anon, authenticated;
grant execute on function public.find_player(text) to postgres, authenticated, service_role;

revoke all on function public.send_gift(text, text, text) from public, anon, authenticated;
grant execute on function public.send_gift(text, text, text) to postgres, authenticated, service_role;

revoke all on function public.gifts_state() from public, anon, authenticated;
grant execute on function public.gifts_state() to postgres, authenticated, service_role;

revoke all on function public.ack_gift(bigint) from public, anon, authenticated;
grant execute on function public.ack_gift(bigint) to postgres, authenticated, service_role;

-- char_price уже доступна authenticated, права не меняются.

commit;
