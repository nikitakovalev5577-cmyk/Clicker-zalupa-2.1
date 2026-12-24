-- =====================================================================
-- Class Clicker — схема базы и серверные функции Supabase
-- =====================================================================
-- Проект: Zalupa clicker (ref: hsibloalewvzmvdgtwdp), регион eu-west-1.
-- Снимок снят 2026-12-22, обновлён 2026-12-23 после миграции достижений,
-- затем 2026-12-24 после миграции версии 3.0 (колесо, подарки, автокликер,
-- улучшения, новые персонажи).
--
-- Это описание структуры, а не миграция. Не запускай файл на рабочей базе.
--
-- Что внутри: 12 таблиц, индексы, RLS-политики, права доступа и 38 функций
-- (RPC), которые вызывает приложение. Полные определения новых и изменённых
-- функций версии 3.0 лежат в supabase/2026-12-23_v3_wheel_gifts_auto.sql.
--
-- Чего НЕТ намеренно:
--   * строк данных (игроки, инвентарь, настройки турнира);
--   * строк-справочников boosters, boxes, effects (это контент, не схема);
--   * таблицы admins (список user_id организаторов);
--   * ключей, паролей, токенов, настроек Auth и прочих секретов.
-- =====================================================================

-- Права на схему public (как в базе).
GRANT USAGE ON SCHEMA public TO anon, authenticated, service_role;

-- Расширения: в проекте установлены pgcrypto 1.3 и uuid-ossp 1.1 (схема
-- extensions), а также pg_stat_statements и supabase_vault. Это обычный
-- набор Supabase. Схема и функции игры их не требуют.

-- ---------------------------------------------------------------------
-- Таблицы
-- ---------------------------------------------------------------------

-- Организаторы турнира. Сама таблица есть, данные не выгружаются.
CREATE TABLE public.admins (
  user_id uuid NOT NULL,
  CONSTRAINT admins_pkey PRIMARY KEY (user_id),
  CONSTRAINT admins_user_id_fkey FOREIGN KEY (user_id) REFERENCES auth.users(id) ON DELETE CASCADE
);

-- Бусты. Строки (названия, цены) — контент, не выгружаются.
CREATE TABLE public.boosters (
  id text NOT NULL,
  name text NOT NULL,
  price integer NOT NULL,
  seconds integer NOT NULL,
  mult integer NOT NULL DEFAULT 1,
  cps integer NOT NULL DEFAULT 0,
  sort integer NOT NULL DEFAULT 0,
  CONSTRAINT boosters_pkey PRIMARY KEY (id),
  CONSTRAINT boosters_price_check CHECK ((price >= 0)),
  CONSTRAINT boosters_seconds_check CHECK (((seconds >= 1) AND (seconds <= 600)))
);

-- Коробки (розыгрыши). Строки не выгружаются.
CREATE TABLE public.boxes (
  id text NOT NULL,
  name text NOT NULL,
  price integer NOT NULL,
  w1 integer NOT NULL,
  w2 integer NOT NULL,
  w3 integer NOT NULL,
  refund_pct integer NOT NULL DEFAULT 30,
  CONSTRAINT boxes_pkey PRIMARY KEY (id),
  CONSTRAINT boxes_price_check CHECK ((price >= 0))
);

-- Эффекты для коробок. Строки не выгружаются.
CREATE TABLE public.effects (
  id text NOT NULL,
  name text NOT NULL,
  rarity integer NOT NULL,
  CONSTRAINT effects_pkey PRIMARY KEY (id),
  CONSTRAINT effects_rarity_check CHECK (((rarity >= 1) AND (rarity <= 3)))
);

-- Инвентарь игрока: бусты и эффекты.
CREATE TABLE public.inventory (
  user_id uuid NOT NULL,
  item_id text NOT NULL,
  qty integer NOT NULL DEFAULT 0,
  CONSTRAINT inventory_pkey PRIMARY KEY (user_id, item_id),
  CONSTRAINT inventory_qty_check CHECK ((qty >= 0)),
  CONSTRAINT inventory_user_id_fkey FOREIGN KEY (user_id) REFERENCES public.profiles(id) ON DELETE CASCADE
);

-- Профиль игрока: баланс, прогресс, буст, внешний вид.
CREATE TABLE public.profiles (
  id uuid NOT NULL,
  nickname text NOT NULL,
  coins bigint NOT NULL DEFAULT 0,
  total bigint NOT NULL DEFAULT 0,
  taps bigint NOT NULL DEFAULT 0,
  power_lvl integer NOT NULL DEFAULT 0,
  owned text[] NOT NULL DEFAULT '{c1}'::text[],
  active text NOT NULL DEFAULT 'c1'::text,
  banned boolean NOT NULL DEFAULT false,
  last_sync timestamp with time zone NOT NULL DEFAULT now(),
  created_at timestamp with time zone NOT NULL DEFAULT now(),
  bottles integer NOT NULL DEFAULT 0,
  life_taps bigint NOT NULL DEFAULT 0,
  boost_id text,
  boost_mult integer NOT NULL DEFAULT 1,
  boost_cps integer NOT NULL DEFAULT 0,
  boost_until timestamp with time zone,
  auto_at timestamp with time zone,
  fx text,
  boxes_opened integer NOT NULL DEFAULT 0,
  auto_lvl integer NOT NULL DEFAULT 0,
  ac_at timestamp with time zone,
  bottle_lvl integer NOT NULL DEFAULT 0,
  boost_lvl integer NOT NULL DEFAULT 0,
  CONSTRAINT profiles_pkey PRIMARY KEY (id),
  CONSTRAINT profiles_auto_lvl_check CHECK (((auto_lvl >= 0) AND (auto_lvl <= 50))),
  CONSTRAINT profiles_bottle_lvl_check CHECK (((bottle_lvl >= 0) AND (bottle_lvl <= 20))),
  CONSTRAINT profiles_boost_lvl_check CHECK (((boost_lvl >= 0) AND (boost_lvl <= 20))),
  CONSTRAINT profiles_id_fkey FOREIGN KEY (id) REFERENCES auth.users(id) ON DELETE CASCADE
);

-- Настройки турнира. Всегда одна строка (id = 1). Данные не выгружаются.
CREATE TABLE public.settings (
  id integer NOT NULL DEFAULT 1,
  started_at timestamp with time zone,
  ends_at timestamp with time zone,
  CONSTRAINT settings_pkey PRIMARY KEY (id),
  CONSTRAINT settings_id_check CHECK ((id = 1))
);

-- Достижения (каталог, 8 строк). Строки не выгружаются.
CREATE TABLE public.achievements (
  id text NOT NULL,
  name text NOT NULL,
  descr text NOT NULL,
  kind text NOT NULL,
  target integer NOT NULL,
  param integer,
  coins bigint NOT NULL DEFAULT 0,
  bottles integer NOT NULL DEFAULT 0,
  fx text,
  fx_name text,
  sort integer NOT NULL DEFAULT 0,
  CONSTRAINT achievements_pkey PRIMARY KEY (id),
  CONSTRAINT achievements_kind_check CHECK ((kind = ANY (ARRAY['life_taps'::text, 'boxes_opened'::text, 'fx_count'::text, 'fx_rarity'::text]))),
  CONSTRAINT achievements_target_check CHECK ((target >= 1)),
  CONSTRAINT achievements_param_check CHECK (((kind = 'fx_rarity'::text) = (param IS NOT NULL))),
  CONSTRAINT achievements_coins_check CHECK ((coins >= 0)),
  CONSTRAINT achievements_bottles_check CHECK ((bottles >= 0)),
  CONSTRAINT achievements_fx_check CHECK ((fx IS NULL) = (fx_name IS NULL)),
  CONSTRAINT achievements_fx_format_check CHECK (((fx IS NULL) OR (fx ~ '^[a-z0-9_]{2,32}$'::text))),
  CONSTRAINT achievements_fx_uq UNIQUE (fx)
);

-- Полученные награды достижений. Строки не выгружаются.
CREATE TABLE public.player_achievements (
  user_id uuid NOT NULL,
  achievement_id text NOT NULL,
  claimed_at timestamp with time zone NOT NULL DEFAULT now(),
  CONSTRAINT player_achievements_pkey PRIMARY KEY (user_id, achievement_id),
  CONSTRAINT player_achievements_user_fkey FOREIGN KEY (user_id) REFERENCES public.profiles(id) ON DELETE CASCADE,
  CONSTRAINT player_achievements_ach_fkey FOREIGN KEY (achievement_id) REFERENCES public.achievements(id) ON DELETE CASCADE
);

-- Награды колеса фортуны (веса не отдаются клиенту, 11 строк). Строки не выгружаются.
CREATE TABLE public.wheel_rewards (
  id text NOT NULL,
  label text NOT NULL,
  kind text NOT NULL,
  amount integer NOT NULL,
  item_id text,
  weight integer NOT NULL,
  rarity integer NOT NULL DEFAULT 1,
  sort integer NOT NULL DEFAULT 0,
  CONSTRAINT wheel_rewards_pkey PRIMARY KEY (id),
  CONSTRAINT wheel_rewards_kind_check CHECK ((kind = ANY (ARRAY['coins'::text, 'bottles'::text, 'booster'::text]))),
  CONSTRAINT wheel_rewards_amount_check CHECK ((amount > 0)),
  CONSTRAINT wheel_rewards_weight_check CHECK ((weight > 0)),
  CONSTRAINT wheel_rewards_rarity_check CHECK (((rarity >= 1) AND (rarity <= 3))),
  CONSTRAINT wheel_rewards_item_check CHECK (((kind = 'booster'::text) = (item_id IS NOT NULL))),
  CONSTRAINT wheel_rewards_item_fkey FOREIGN KEY (item_id) REFERENCES public.boosters(id)
);

-- Время последнего вращения колеса. Строки не выгружаются.
CREATE TABLE public.wheel_spins (
  user_id uuid NOT NULL,
  last_spin timestamp with time zone NOT NULL DEFAULT now(),
  last_reward text,
  CONSTRAINT wheel_spins_pkey PRIMARY KEY (user_id),
  CONSTRAINT wheel_spins_user_fkey FOREIGN KEY (user_id) REFERENCES public.profiles(id) ON DELETE CASCADE,
  CONSTRAINT wheel_spins_reward_fkey FOREIGN KEY (last_reward) REFERENCES public.wheel_rewards(id) ON DELETE SET NULL
);

-- Подарки бустеров и уведомления. Строки не выгружаются.
CREATE TABLE public.gifts (
  id bigint NOT NULL DEFAULT nextval('public.gifts_id_seq'::regclass),
  sender_id uuid NOT NULL,
  receiver_id uuid NOT NULL,
  item_id text NOT NULL,
  token text NOT NULL,
  seen boolean NOT NULL DEFAULT false,
  created_at timestamp with time zone NOT NULL DEFAULT now(),
  CONSTRAINT gifts_pkey PRIMARY KEY (id),
  CONSTRAINT gifts_sender_fkey FOREIGN KEY (sender_id) REFERENCES public.profiles(id) ON DELETE CASCADE,
  CONSTRAINT gifts_receiver_fkey FOREIGN KEY (receiver_id) REFERENCES public.profiles(id) ON DELETE CASCADE,
  CONSTRAINT gifts_item_fkey FOREIGN KEY (item_id) REFERENCES public.boosters(id),
  CONSTRAINT gifts_token_check CHECK ((token ~ '^[A-Za-z0-9_-]{8,64}$'::text)),
  CONSTRAINT gifts_sender_token_uq UNIQUE (sender_id, token)
);
CREATE SEQUENCE public.gifts_id_seq START WITH 1 INCREMENT BY 1 NO MINVALUE NO MAXVALUE CACHE 1;
ALTER SEQUENCE public.gifts_id_seq OWNED BY public.gifts.id;

-- ---------------------------------------------------------------------
-- Индексы (кроме индексов первичных ключей, они создаются автоматически)
-- ---------------------------------------------------------------------
CREATE UNIQUE INDEX profiles_nick_uq ON public.profiles USING btree (lower(nickname));
CREATE INDEX profiles_total_idx ON public.profiles USING btree (total DESC, created_at);
CREATE INDEX gifts_inbox_idx ON public.gifts USING btree (receiver_id, id DESC) WHERE (NOT seen);

-- ---------------------------------------------------------------------
-- Row Level Security
-- ---------------------------------------------------------------------
-- RLS включён на всех таблицах. Политики есть только на чтение.
-- Вся запись идёт через функции SECURITY DEFINER ниже.
ALTER TABLE public.achievements ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.admins ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.boosters ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.boxes ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.effects ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.inventory ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.player_achievements ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.profiles ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.settings ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.gifts ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.wheel_rewards ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.wheel_spins ENABLE ROW LEVEL SECURITY;

CREATE POLICY "own profile" ON public.profiles FOR SELECT TO public USING ((id = auth.uid()));
CREATE POLICY "read settings" ON public.settings FOR SELECT TO public USING (true);

-- ---------------------------------------------------------------------
-- Права на таблицы
-- ---------------------------------------------------------------------
-- Как в базе (владелец — postgres). Роль MAINTAIN есть с PostgreSQL 17.
GRANT SELECT, INSERT, UPDATE, DELETE, TRUNCATE, REFERENCES, TRIGGER, MAINTAIN
  ON TABLE public.admins, public.boosters, public.boxes, public.effects,
           public.inventory, public.profiles, public.settings
  TO anon, authenticated, service_role;

-- Новые таблицы достижений закрыты от клиентов: у PUBLIC, anon и
-- authenticated прав нет, только у владельца и service_role.
-- Доступ к ним идёт через SECURITY DEFINER функции.
REVOKE ALL ON TABLE public.achievements FROM PUBLIC, anon, authenticated;
REVOKE ALL ON TABLE public.player_achievements FROM PUBLIC, anon, authenticated;
GRANT ALL ON TABLE public.achievements TO service_role;
GRANT ALL ON TABLE public.player_achievements TO service_role;

-- Таблицы версии 3.0 тоже закрыты от клиентов: только SERVICE_ROLE и функции.
REVOKE ALL ON TABLE public.gifts, public.wheel_rewards, public.wheel_spins FROM PUBLIC, anon, authenticated;
GRANT ALL ON TABLE public.gifts, public.wheel_rewards, public.wheel_spins TO service_role;
GRANT USAGE, SELECT ON SEQUENCE public.gifts_id_seq TO service_role;

-- ---------------------------------------------------------------------
-- Функции (RPC)
-- ---------------------------------------------------------------------
-- Определения сняты через pg_get_functiondef() без изменений.

CREATE OR REPLACE FUNCTION public.achievement_value(uid uuid, kind text, param integer)
 RETURNS bigint
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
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
$function$
;

CREATE OR REPLACE FUNCTION public.achievements_state()
 RETURNS json
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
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
$function$
;

CREATE OR REPLACE FUNCTION public.active_now()
 RETURNS boolean
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$ select coalesce(started_at is not null and now() < ends_at, false) from settings where id=1 $function$
;

CREATE OR REPLACE FUNCTION public.admin_ban(pid uuid, b boolean)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
begin
  if not is_admin() then raise exception 'forbidden'; end if;
  update profiles set banned=b where id=pid;
end $function$
;

CREATE OR REPLACE FUNCTION public.admin_players()
 RETURNS SETOF profiles
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
begin
  if not is_admin() then raise exception 'forbidden'; end if;
  return query select * from profiles order by total desc;
end $function$
;

CREATE OR REPLACE FUNCTION public.admin_reset()
 RETURNS json
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
begin
  if not is_admin() then raise exception 'forbidden'; end if;
  update profiles set coins=0,total=0,taps=0,power_lvl=0,owned='{c1}',active='c1',boost_id=null,boost_mult=1,boost_cps=0,boost_until=null where true;
  update settings set started_at=null, ends_at=null where id=1;
  return tournament();
end $function$
;

CREATE OR REPLACE FUNCTION public.admin_set_booster(bid text, pr integer, secs integer)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
begin
  if not is_admin() then raise exception 'forbidden'; end if;
  update boosters set price=pr, seconds=secs where id=bid;
end $function$
;

CREATE OR REPLACE FUNCTION public.admin_start(mins integer DEFAULT 10080)
 RETURNS json
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
begin
  if not is_admin() then raise exception 'forbidden'; end if;
  if mins is null or mins < 1 or mins > 43200 then raise exception 'bad_duration'; end if;
  update settings set started_at=coalesce(started_at,now()), ends_at=now()+make_interval(mins=>mins)
    where id=1 and (started_at is null or ends_at>now());
  return tournament();
end $function$
;

CREATE OR REPLACE FUNCTION public.admin_stats()
 RETURNS json
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
begin
  if not is_admin() then raise exception 'forbidden'; end if;
  return (select json_build_object('players',count(*),'banned',count(*) filter(where banned),
    'taps',coalesce(sum(taps),0),'coins',coalesce(sum(total),0)) from profiles);
end $function$
;

CREATE OR REPLACE FUNCTION public.admin_wipe_extras()
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
begin
  if not is_admin() then raise exception 'forbidden'; end if;
  update profiles set bottles=0, life_taps=0, fx=null, boxes_opened=0 where true;
  delete from inventory where true;
  delete from player_achievements where true;
end $function$
;

CREATE OR REPLACE FUNCTION public.buy_boost(bid text)
 RETURNS profiles
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare p profiles; pr int;
begin
  select price into pr from boosters where id=bid;
  update profiles set bottles=bottles-pr where id=auth.uid() and not banned and bottles>=pr;
  if found then
    insert into inventory values(auth.uid(),bid,1) on conflict(user_id,item_id) do update set qty=inventory.qty+1;
  end if;
  select * into p from profiles where id=auth.uid();
  return p;
end $function$
;

CREATE OR REPLACE FUNCTION public.buy_char(cid text)
 RETURNS profiles
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare p profiles; pr bigint;
begin
  pr := char_price(cid);
  select * into p from profiles where id=auth.uid() for update;
  if p.id is null or p.banned or pr is null or not active_now() then return p; end if;
  if not (cid=any(p.owned)) and p.coins>=pr then
    update profiles set coins=coins-pr, owned=owned||cid, active=cid where id=p.id returning * into p;
  end if;
  return p;
end $function$
;

CREATE OR REPLACE FUNCTION public.buy_upgrade()
 RETURNS profiles
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare p profiles; c bigint;
begin
  select * into p from profiles where id=auth.uid() for update;
  if p.id is null or p.banned or not active_now() then return p; end if;
  c := floor(20*power(1.35::float8,p.power_lvl));
  if p.coins>=c then
    update profiles set coins=coins-c, power_lvl=power_lvl+1 where id=p.id returning * into p;
  end if;
  return p;
end $function$
;

CREATE OR REPLACE FUNCTION public.char_price(cid text)
 RETURNS bigint
 LANGUAGE sql
 IMMUTABLE
AS $function$ select case cid when 'c1' then 0 when 'c2' then 500 when 'c3' then 2000 when 'c4' then 5000
   when 'c5' then 12000 when 'c6' then 30000 when 'c7' then 80000 else null end $function$
;

CREATE OR REPLACE FUNCTION public.claim_achievement(aid text)
 RETURNS json
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  uid  uuid := auth.uid();
  p    public.profiles;
  a    public.achievements;
  prog bigint;
begin
  if uid is null then raise exception 'not_authenticated'; end if;
  select * into p from public.profiles where id = uid for update;
  if p.id is null then raise exception 'not_authenticated'; end if;
  if p.banned then
    return json_build_object('ok', false, 'reason', 'banned');
  end if;
  select * into a from public.achievements where id = aid;
  if a.id is null then
    return json_build_object('ok', false, 'reason', 'bad_achievement');
  end if;
  if exists(select 1 from public.player_achievements where user_id = uid and achievement_id = aid) then
    return json_build_object('ok', false, 'reason', 'already_claimed');
  end if;
  prog := public.achievement_value(uid, a.kind, a.param);
  if prog < a.target then
    return json_build_object('ok', false, 'reason', 'not_completed', 'progress', prog);
  end if;
  insert into public.player_achievements(user_id, achievement_id)
  values (uid, aid)
  on conflict (user_id, achievement_id) do nothing;
  if not found then
    return json_build_object('ok', false, 'reason', 'already_claimed');
  end if;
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
$function$
;

CREATE OR REPLACE FUNCTION public.create_profile(nick text)
 RETURNS profiles
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare p profiles;
begin
  if auth.uid() is null then raise exception 'not_authenticated'; end if;
  if nick !~ '^[A-Za-z0-9_А-Яа-яЁё]{3,16}$' then raise exception 'bad_nickname'; end if;
  insert into profiles(id,nickname) values(auth.uid(),nick) returning * into p;
  return p;
exception when unique_violation then raise exception 'nickname_taken';
end $function$
;
CREATE OR REPLACE FUNCTION public.get_me()
 RETURNS profiles
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare p profiles;
begin
  perform settle_auto();
  select * into p from profiles where id=auth.uid();
  return p;
end $function$
;

CREATE OR REPLACE FUNCTION public.is_admin()
 RETURNS boolean
 LANGUAGE sql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$ select exists(select 1 from admins where user_id=auth.uid()) $function$
;

CREATE OR REPLACE FUNCTION public.leaderboard()
 RETURNS json
 LANGUAGE sql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  select json_build_object(
    'top', coalesce((select json_agg(t) from (
        select row_number() over(order by total desc, created_at) as place, nickname, total
        from profiles where not banned order by total desc, created_at limit 100) t),'[]'::json),
    'me', (select json_build_object('place',
        (select count(*)+1 from profiles x where not x.banned and (x.total>p.total or (x.total=p.total and x.created_at<p.created_at))),
        'total',p.total) from profiles p where p.id=auth.uid() and not p.banned),
    'started_at',(select started_at from settings), 'ends_at',(select ends_at from settings), 'now', now()) $function$
;

CREATE OR REPLACE FUNCTION public.open_box(bid text)
 RETURNS json
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare p profiles; b boxes; e effects; r float8; rar int; dup boolean; back int := 0;
begin
  select * into p from profiles where id=auth.uid() for update;
  select * into b from boxes where id=bid;
  if p.id is null or b.id is null or p.banned or p.bottles<b.price then return null; end if;
  r := random()*(b.w1+b.w2+b.w3);
  rar := case when r<b.w1 then 1 when r<b.w1+b.w2 then 2 else 3 end;
  select * into e from effects where rarity=rar order by random() limit 1;
  dup := exists(select 1 from inventory where user_id=p.id and item_id='fx_'||e.id);
  if dup then back := b.price*b.refund_pct/100;
  else insert into inventory values(p.id,'fx_'||e.id,1); end if;
  update profiles set bottles=bottles-b.price+back, boxes_opened=boxes_opened+1 where id=p.id;
  return json_build_object('id',e.id,'name',e.name,'rarity',e.rarity,'dup',dup,'refund',back);
end $function$
;

CREATE OR REPLACE FUNCTION public.reset_me()
 RETURNS profiles
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare p profiles;
begin
  update profiles set coins=0,total=0,taps=0,power_lvl=0,owned='{c1}',active='c1'
    where id=auth.uid() and not banned and active_now() returning * into p;
  if p.id is null then select * into p from profiles where id=auth.uid(); end if;
  return p;
end $function$
;

CREATE OR REPLACE FUNCTION public.set_char(cid text)
 RETURNS profiles
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare p profiles;
begin
  update profiles set active=cid where id=auth.uid() and cid=any(owned) and not banned returning * into p;
  if p.id is null then select * into p from profiles where id=auth.uid(); end if;
  return p;
end $function$
;

CREATE OR REPLACE FUNCTION public.set_fx(fid text)
 RETURNS profiles
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare p profiles;
begin
  update profiles set fx=nullif(fid,'') where id=auth.uid() and not banned
    and (fid='' or exists(select 1 from inventory where user_id=auth.uid() and item_id='fx_'||fid));
  select * into p from profiles where id=auth.uid();
  return p;
end $function$
;

CREATE OR REPLACE FUNCTION public.settle_auto()
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare p profiles; upto timestamptz; n int;
begin
  select * into p from profiles where id=auth.uid() for update;
  if p.id is null or p.banned or p.boost_cps=0 or p.auto_at is null then return; end if;
  upto := least(clock_timestamp(), p.boost_until, (select ends_at from settings where id=1));
  n := greatest(0, floor(extract(epoch from upto-p.auto_at)*p.boost_cps)::int);
  if n>0 then
    update profiles set coins=coins+n*(1+power_lvl), total=total+n*(1+power_lvl), auto_at=auto_at+make_interval(secs=>n::float8/boost_cps) where id=p.id;
  end if;
end $function$
;

CREATE OR REPLACE FUNCTION public.shop()
 RETURNS json
 LANGUAGE sql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
 select json_build_object('boosters',(select json_agg(b order by sort) from boosters b),
  'boxes',(select json_agg(x order by price) from boxes x),
  'effects',(select json_agg(f order by rarity,id) from effects f),
  'inv',coalesce((select json_object_agg(item_id,qty) from inventory where user_id=auth.uid()),'{}'::json)) $function$
;

CREATE OR REPLACE FUNCTION public.sync_taps(n integer)
 RETURNS profiles
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare p profiles; ok int; earn bigint; t timestamptz; w0 timestamptz; frac float8 := 0;
begin
  perform settle_auto();
  select * into p from profiles where id=auth.uid() for update;
  if p.id is null or p.banned or not active_now() then return p; end if;
  t := clock_timestamp();
  w0 := greatest(p.last_sync, t-interval '10 seconds');
  ok := greatest(0, least(n, floor(extract(epoch from t-w0)*12)::int));
  if ok = 0 then return p; end if;
  if p.boost_mult>1 and p.boost_until>w0 then
    frac := extract(epoch from least(t,p.boost_until)-w0)/extract(epoch from t-w0);
  end if;
  earn := round(ok::float8*(1+p.power_lvl)*(1+(p.boost_mult-1)*frac));
  update profiles set coins=coins+earn, total=total+earn, taps=taps+ok,
    bottles=bottles+((life_taps+ok)/100-life_taps/100)::int, life_taps=life_taps+ok, last_sync=t
    where id=p.id returning * into p;
  return p;
end $function$
;

CREATE OR REPLACE FUNCTION public.tournament()
 RETURNS json
 LANGUAGE sql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$ select json_build_object('started_at',started_at,'ends_at',ends_at,'now',now()) from settings where id=1 $function$
;

CREATE OR REPLACE FUNCTION public.use_boost(bid text)
 RETURNS profiles
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare p profiles; b boosters; t timestamptz := clock_timestamp();
begin
  perform settle_auto();
  select * into p from profiles where id=auth.uid() for update;
  select * into b from boosters where id=bid;
  if p.id is null or b.id is null or p.banned or not active_now() or coalesce(p.boost_until>t,false) then return p; end if;
  update inventory set qty=qty-1 where user_id=p.id and item_id=bid and qty>0;
  if found then
    update profiles set boost_id=b.id, boost_mult=b.mult, boost_cps=b.cps, auto_at=t, last_sync=t,
      boost_until=least(t+make_interval(secs=>b.seconds),(select ends_at from settings where id=1))
      where id=p.id returning * into p;
  end if;
  return p;
end $function$
;

-- ---------------------------------------------------------------------
-- Права на функции
-- ---------------------------------------------------------------------
-- Как в базе: EXECUTE у PUBLIC отозван. anon может вызывать только
-- leaderboard() и tournament(). settle_auto() доступна только владельцу
-- и service_role: её зовут другие функции, а не приложение.
REVOKE ALL ON FUNCTION public.achievement_value(uuid, text, integer) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.achievement_value(uuid, text, integer) TO postgres, service_role;
REVOKE ALL ON FUNCTION public.achievements_state() FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.achievements_state() TO postgres, authenticated, service_role;
REVOKE ALL ON FUNCTION public.active_now() FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.active_now() TO postgres, authenticated, service_role;
REVOKE ALL ON FUNCTION public.admin_ban(uuid, boolean) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.admin_ban(uuid, boolean) TO postgres, authenticated, service_role;
REVOKE ALL ON FUNCTION public.admin_players() FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.admin_players() TO postgres, authenticated, service_role;
REVOKE ALL ON FUNCTION public.admin_reset() FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.admin_reset() TO postgres, authenticated, service_role;
REVOKE ALL ON FUNCTION public.admin_set_booster(text, integer, integer) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.admin_set_booster(text, integer, integer) TO postgres, authenticated, service_role;
REVOKE ALL ON FUNCTION public.admin_start(integer) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.admin_start(integer) TO postgres, authenticated, service_role;
REVOKE ALL ON FUNCTION public.admin_stats() FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.admin_stats() TO postgres, authenticated, service_role;
REVOKE ALL ON FUNCTION public.admin_wipe_extras() FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.admin_wipe_extras() TO postgres, authenticated, service_role;
REVOKE ALL ON FUNCTION public.buy_boost(text) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.buy_boost(text) TO postgres, authenticated, service_role;
REVOKE ALL ON FUNCTION public.buy_char(text) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.buy_char(text) TO postgres, authenticated, service_role;
REVOKE ALL ON FUNCTION public.buy_upgrade() FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.buy_upgrade() TO postgres, authenticated, service_role;
REVOKE ALL ON FUNCTION public.char_price(text) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.char_price(text) TO postgres, authenticated, service_role;
REVOKE ALL ON FUNCTION public.claim_achievement(text) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.claim_achievement(text) TO postgres, authenticated, service_role;
REVOKE ALL ON FUNCTION public.create_profile(text) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.create_profile(text) TO postgres, authenticated, service_role;
REVOKE ALL ON FUNCTION public.get_me() FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.get_me() TO postgres, authenticated, service_role;
REVOKE ALL ON FUNCTION public.is_admin() FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.is_admin() TO postgres, authenticated, service_role;
REVOKE ALL ON FUNCTION public.leaderboard() FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.leaderboard() TO postgres, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.open_box(text) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.open_box(text) TO postgres, authenticated, service_role;
REVOKE ALL ON FUNCTION public.reset_me() FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.reset_me() TO postgres, authenticated, service_role;
REVOKE ALL ON FUNCTION public.set_char(text) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.set_char(text) TO postgres, authenticated, service_role;
REVOKE ALL ON FUNCTION public.set_fx(text) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.set_fx(text) TO postgres, authenticated, service_role;
REVOKE ALL ON FUNCTION public.settle_auto() FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.settle_auto() TO postgres, service_role;
REVOKE ALL ON FUNCTION public.shop() FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.shop() TO postgres, authenticated, service_role;
REVOKE ALL ON FUNCTION public.sync_taps(integer) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.sync_taps(integer) TO postgres, authenticated, service_role;
REVOKE ALL ON FUNCTION public.tournament() FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.tournament() TO postgres, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.use_boost(text) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.use_boost(text) TO postgres, authenticated, service_role;

-- ---------------------------------------------------------------------
-- Примечания
-- ---------------------------------------------------------------------
-- 1. Права по умолчанию. В базе для роли postgres настроены
--    ALTER DEFAULT PRIVILEGES в схеме public: новые таблицы сразу получают
--    права для anon, authenticated, service_role, новые функции — EXECUTE
--    для anon, authenticated, service_role, новые последовательности — права
--    для тех же ролей. Это стандартная настройка Supabase. Поэтому у новых
--    функций EXECUTE для anon появляется сам; если это не нужно, его надо
--    отозвать явно, как сделано для всех функций выше, кроме leaderboard()
--    и tournament().
-- 2. Триггеров, представлений и пользовательских типов
--    в схеме public нет. Из последовательностей только gifts_id_seq
--    (для gifts.id, версия 3.0).
-- 3. Функции open_box(), set_fx(), settle_auto(), active_now(), shop() и
--    таблицы boxes, effects используются текущим index.html: ящики, коллекция
--    эффектов, бустеры.
-- 4. Комментариев к таблицам, колонкам и функциям в базе нет.
-- 5. Снимок обновлён 2026-12-23 после миграции достижений
--    (версия в supabase_migrations.schema_migrations: 20261223073801).
--    Копия схемы до миграции: supabase/backups/schema_2026-12-23_before_achievements.sql.
-- 6. Миграция 3.0 применена 2026-12-24 (версия 20261224030759).
--    Копия схемы до неё — schema.sql из коммита cc94964.
--    Добавлены таблицы gifts, wheel_rewards, wheel_spins, колонки профиля
--    auto_lvl, ac_at, bottle_lvl, boost_lvl, функции spin_wheel(),
--    wheel_state(), find_player(text), send_gift(text, text, text),
--    gifts_state(), ack_gift(bigint), buy_autoclicker(),
--    upgrade_autoclicker(), buy_bottle_upgrade(), buy_boost_upgrade(),
--    settle_autoclicker() (закрыта от клиентов). Изменены get_me(),
--    sync_taps(), use_boost(), char_price(), reset_me(), admin_reset(),
--    admin_wipe_extras(); бустер 'auto' переименован в «Авто-буст».
--    Новые RPC доступны только authenticated; anon — нет. Полные
--    определения — в supabase/2026-12-23_v3_wheel_gifts_auto.sql.
