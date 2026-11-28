-- 28/11/2026 · The Private Salon, fase 1 (brief di Elena del 28/11: claude/sviluppo/private-salon/brief.md; analisi: analisi-2026-11-28.md)
-- Scelte di Elena del 28/11: «Hostess Gift» (niente «premi»/«rewards»), Legal dopo l'anteprima, diamanti di laboratorio ammessi se dichiarati, fase 1 stretta.
-- Si applica SOLO dopo l'OK di Elena e la risposta del Legal (LEG-016). Si può rieseguire: non cancella dati. Interruttore: app_config.PRIVATE_SALON_ON.
-- Regole di sicurezza (brief, 23):
--   * tutte le tabelle hanno la RLS accesa e nessuna policy: dal sito si passa solo dalle funzioni qui sotto;
--   * il seller entra con il suo link del pannello (staff_tokens, ruolo «jeweler»): la gemmologa/amministrazione NON vede i dati delle clienti;
--   * la hostess entra con il suo link personale e vede solo totali, mai acquisti, wishlist o email delle amiche, e solo dopo l'evento;
--   * l'invitata entra con l'email verificata (codice di 6 cifre): il link d'invito da solo non apre il catalogo, serve l'approvazione;
--   * nessun indirizzo, nessuna mappa, nessuna posizione: i campi non esistono.

-- ============================================================ interruttore e controlli
insert into public.app_config (key, value) values ('PRIVATE_SALON_ON', 'false') on conflict (key) do nothing;
create or replace function public._salon_on() returns boolean language sql stable set search_path = public as $$
  select coalesce((select value from app_config where key = 'PRIVATE_SALON_ON'), 'false') = 'true' $$;

-- il seller dal suo link del pannello (mai il token della gemmologa)
create or replace function public._salon_jeweler(p_token text) returns uuid language plpgsql stable security definer set search_path = public as $$
declare v uuid;
begin
  if not _salon_on() then raise exception 'salon off' using errcode = 'P0001'; end if;
  select jeweler_id into v from staff_tokens where token = p_token and role = 'jeweler' and jeweler_id is not null;
  if v is null then raise exception 'Token non valido' using errcode = '28000'; end if;
  return v;
end $$;

create or replace function public._hex(n int) returns text language sql volatile as $$
  select left(replace(gen_random_uuid()::text, '-', '') || replace(gen_random_uuid()::text, '-', ''), n) $$;

-- ============================================================ tabelle
-- catalogo privato del seller, indipendente dalle dirette (le tabelle pieces/piece_photos delle dirette sono pubbliche)
create table if not exists public.salon_pieces (
  id          uuid primary key default gen_random_uuid(),
  jeweler_id  uuid not null references public.jewelers(id) on delete cascade,
  code        text not null check (code ~ '^[A-Z0-9-]{3,16}$'),          -- codice breve per il QR e la ricerca a mano
  name        text not null check (length(btrim(name)) between 1 and 120),
  description text check (length(description) <= 2000),
  price_cents bigint check (price_cents is null or price_cents >= 0),
  currency    text not null default 'EUR' check (currency ~ '^[A-Z]{3}$'),
  buy_url     text check (buy_url is null or (buy_url ~ '^https://[^\s]{4,}$' and length(buy_url) <= 500)),   -- (Postgres: ripetizioni al massimo 255)
  metal text, stones text, carats text, treatments text, origin text, report text, measures text, delivery text,   -- dichiarazioni del seller (condizioni 11)
  in_sample   boolean not null default true,                               -- presente nel campionario portato al Salon
  active      boolean not null default true,
  created_at  timestamptz not null default now(),
  updated_at  timestamptz not null default now(),
  unique (jeweler_id, code)
);
create table if not exists public.salon_piece_photos (       -- foto ridotte nel browser (max ~1200 px); si leggono solo dalle funzioni
  piece_id   uuid primary key references public.salon_pieces(id) on delete cascade,
  data       text not null check (data ~ '^data:image/(jpeg|webp|png);base64,' and length(data) < 700000),
  updated_at timestamptz not null default now()
);
create table if not exists public.salon_hostesses (           -- rubrica privata del seller: nessuna directory pubblica
  id         uuid primary key default gen_random_uuid(),
  jeweler_id uuid not null references public.jewelers(id) on delete cascade,
  name       text not null check (length(btrim(name)) between 1 and 80),
  email      text check (email is null or email ~* '^[^@\s]+@[^@\s]+\.[^@\s]+$'),
  created_at timestamptz not null default now()
);
create unique index if not exists salon_hostesses_email on public.salon_hostesses (jeweler_id, lower(email)) where email is not null;
create table if not exists public.salons (
  id              uuid primary key default gen_random_uuid(),
  jeweler_id      uuid not null references public.jewelers(id) on delete cascade,
  name            text not null check (length(btrim(name)) between 1 and 120),
  description     text check (length(description) <= 2000),
  starts_at       timestamptz not null,
  tz              text not null default 'Europe/Rome',
  lang            text not null default 'en' check (lang in ('en','it','fr','ru','ar')),
  currency        text not null default 'EUR' check (currency ~ '^[A-Z]{3}$'),
  max_guests      int check (max_guests is null or max_guests between 1 and 60),
  catalog_until   timestamptz not null,
  status          text not null default 'scheduled' check (status in ('scheduled','done','cancelled')),
  hostess_id      uuid references public.salon_hostesses(id) on delete set null,
  host_token      text not null unique default public._hex(48),
  host_accepted_at timestamptz,
  host_show_name  boolean not null default true,                 -- la hostess sceglie se il suo nome compare nell'invito
  invite_token    text not null unique default public._hex(24),
  invite_until    timestamptz not null,                           -- scadenza del link d'invito
  gift_kind       text not null default 'percent' check (gift_kind in ('percent','fixed','none')),
  gift_percent    numeric(5,2) check (gift_percent is null or gift_percent between 0 and 50),
  gift_fixed_cents bigint check (gift_fixed_cents is null or gift_fixed_cents >= 0),
  gift_min_cents  bigint check (gift_min_cents is null or gift_min_cents >= 0),   -- soglia minima di venduto ammissibile
  gift_max_cents  bigint check (gift_max_cents is null or gift_max_cents >= 0),   -- massimale del dono
  gift_excluded   uuid[] not null default '{}',                   -- pezzi esclusi dal calcolo
  gift_status     text not null default 'pending' check (gift_status in ('pending','confirmed','available','redeemed','cancelled','expired')),
  gift_final_cents bigint check (gift_final_cents is null or gift_final_cents >= 0),
  gift_note       text check (length(gift_note) <= 500),
  followup        boolean not null default true,                  -- email di ringraziamento e wishlist (solo a chi l'ha accettato)
  declared_at     timestamptz not null,                           -- dichiarazione del seller su sicurezza, assicurazione e responsabilità (brief, 24)
  declaration_version text not null,
  created_at      timestamptz not null default now(),
  updated_at      timestamptz not null default now(),
  check (catalog_until >= starts_at)
);
create index if not exists salons_jeweler on public.salons (jeweler_id, starts_at desc);
create table if not exists public.salon_items (
  salon_id  uuid not null references public.salons(id) on delete cascade,
  piece_id  uuid not null references public.salon_pieces(id) on delete cascade,
  event_price_cents bigint check (event_price_cents is null or event_price_cents >= 0),   -- prezzo riservato all'evento
  position  int not null default 0,
  primary key (salon_id, piece_id)
);
create table if not exists public.salon_guests (
  salon_id   uuid not null references public.salons(id) on delete cascade,
  user_id    uuid not null references auth.users(id) on delete cascade,
  name       text check (length(name) <= 80),
  status     text not null default 'pending' check (status in ('pending','approved','declined','revoked')),
  rsvp       text not null default 'yes' check (rsvp in ('yes','no')),
  followup_ok boolean not null default false,       -- consenso alle email dopo l'evento
  share_wishlist boolean not null default false,    -- il seller vede la wishlist di questa invitata solo se lei lo sceglie
  created_at timestamptz not null default now(),
  decided_at timestamptz,
  primary key (salon_id, user_id)
);
create table if not exists public.salon_guest_list (            -- email già approvate dal seller: entrano senza attesa
  salon_id uuid not null references public.salons(id) on delete cascade,
  email    text not null check (email = lower(email) and email ~ '^[^@\s]+@[^@\s]+\.[^@\s]+$'),
  primary key (salon_id, email)
);
create table if not exists public.salon_wishlist (
  salon_id   uuid not null references public.salons(id) on delete cascade,
  user_id    uuid not null references auth.users(id) on delete cascade,
  piece_id   uuid not null references public.salon_pieces(id) on delete cascade,
  created_at timestamptz not null default now(),
  primary key (salon_id, user_id, piece_id)
);
create table if not exists public.salon_questions (           -- «Chiedi al gioielliere»
  id          bigserial primary key,
  salon_id    uuid not null references public.salons(id) on delete cascade,
  user_id     uuid not null references auth.users(id) on delete cascade,
  piece_id    uuid references public.salon_pieces(id) on delete set null,
  body        text not null check (length(btrim(body)) between 1 and 1000),
  created_at  timestamptz not null default now(),
  done_at     timestamptz
);
create table if not exists public.salon_sales (                -- vendite registrate a mano dal seller: Uniqaia non incassa
  id            uuid primary key default gen_random_uuid(),
  salon_id      uuid not null references public.salons(id) on delete cascade,
  piece_id      uuid references public.salon_pieces(id) on delete set null,
  order_ref     text not null check (length(btrim(order_ref)) between 1 and 60),
  amount_cents  bigint not null check (amount_cents > 0),
  currency      text not null check (currency ~ '^[A-Z]{3}$'),
  method        text not null check (method in ('pos','web','other')),
  sold_at       timestamptz not null default now(),
  eligible      boolean not null default true,               -- conta per il dono della hostess
  refunded_cents bigint not null default 0 check (refunded_cents >= 0),
  note          text check (length(note) <= 300),
  source        text not null default 'manual' check (source in ('manual','verified')),
  created_at    timestamptz not null default now(),
  unique (salon_id, order_ref),                              -- niente vendite doppie
  check (refunded_cents <= amount_cents)
);
create table if not exists public.salon_followups (
  salon_id  uuid not null references public.salons(id) on delete cascade,
  user_id   uuid not null references auth.users(id) on delete cascade,
  step      text not null check (step in ('thanks','wishlist','host')),
  outbox_id bigint,
  created_at timestamptz not null default now(),
  primary key (salon_id, user_id, step)
);
create table if not exists public.salon_audit (
  id bigserial primary key, salon_id uuid, jeweler_id uuid, actor text not null, action text not null,
  at timestamptz not null default now(), detail jsonb
);
alter table public.applications add column if not exists channels text[] not null default '{live}';
alter table public.applications drop constraint if exists applications_channels_ok;
alter table public.applications add constraint applications_channels_ok check (channels <@ array['live','salon']::text[] and cardinality(channels) between 1 and 2);

do $$ declare t text; begin
  foreach t in array array['salon_pieces','salon_piece_photos','salon_hostesses','salons','salon_items','salon_guests','salon_guest_list','salon_wishlist',
                           'salon_questions','salon_sales','salon_followups','salon_audit'] loop
    execute format('alter table public.%I enable row level security', t);
    execute format('revoke all on public.%I from anon, authenticated', t);
  end loop;
end $$;

-- ============================================================ calcoli
-- Dono della hostess: sul venduto ammissibile (vendite «eligible», meno i rimborsi, senza i pezzi esclusi). Uniqaia calcola, il seller paga in gioielli.
create or replace function public._salon_gift(p_salon uuid) returns jsonb language plpgsql stable security definer set search_path = public as $$
declare s salons; v_tot bigint; v_gift bigint;
begin
  select * into s from salons where id = p_salon;
  select coalesce(sum(x.amount_cents - x.refunded_cents), 0) into v_tot from salon_sales x
   where x.salon_id = p_salon and x.eligible and x.currency = s.currency and (x.piece_id is null or not (x.piece_id = any (s.gift_excluded)));
  v_gift := case
    when s.gift_kind = 'none' then 0
    when s.gift_min_cents is not null and v_tot < s.gift_min_cents then 0
    when s.gift_kind = 'fixed' then coalesce(s.gift_fixed_cents, 0)
    else floor(v_tot * coalesce(s.gift_percent, 0) / 100.0)::bigint end;
  if s.gift_max_cents is not null then v_gift := least(v_gift, s.gift_max_cents); end if;
  return jsonb_build_object('eligible_cents', v_tot, 'gift_cents', v_gift, 'currency', s.currency,
    'final_cents', s.gift_final_cents, 'status', s.gift_status);
end $$;

create or replace function public._salon_piece_json(p salon_pieces, p_price bigint, p_wish boolean) returns jsonb language sql stable security definer set search_path = public as $$
  select jsonb_build_object('id', p.id, 'code', p.code, 'name', p.name, 'description', p.description,
    'price_cents', coalesce(p_price, p.price_cents), 'list_price_cents', p.price_cents, 'event_price', p_price is not null, 'currency', p.currency,
    'buy_url', p.buy_url, 'metal', p.metal, 'stones', p.stones, 'carats', p.carats, 'treatments', p.treatments, 'origin', p.origin,
    'report', p.report, 'measures', p.measures, 'delivery', p.delivery, 'in_sample', p.in_sample,
    'has_photo', exists (select 1 from salon_piece_photos f where f.piece_id = p.id), 'wish', coalesce(p_wish, false)) $$;

-- ============================================================ seller (link del pannello)
create or replace function public.salon_me(p_token text) returns jsonb language plpgsql stable security definer set search_path = public as $$
declare v uuid := _salon_jeweler(p_token); j jewelers;
begin
  select * into j from jewelers where id = v;
  return jsonb_build_object('id', j.id, 'name', j.name, 'slug', j.slug, 'declaration_version', '0.1-bozza-2026-11-28');
end $$;

create or replace function public.salon_pieces_list(p_token text) returns jsonb language plpgsql stable security definer set search_path = public as $$
declare v uuid := _salon_jeweler(p_token);
begin
  return coalesce((select jsonb_agg(_salon_piece_json(p, null, false) order by p.created_at desc) from salon_pieces p where p.jeweler_id = v and p.active), '[]'::jsonb);
end $$;

create or replace function public.salon_piece_save(p_token text, p jsonb) returns uuid language plpgsql security definer set search_path = public as $$
declare v uuid := _salon_jeweler(p_token); v_id uuid := nullif(p ->> 'id', '')::uuid; v_code text := upper(btrim(coalesce(p ->> 'code', '')));
  f text := nullif(p ->> 'photo', '');
begin
  if v_code = '' then
    loop v_code := upper(substr(_hex(6), 1, 6)); exit when not exists (select 1 from salon_pieces where jeweler_id = v and code = v_code); end loop;
  end if;
  if v_id is null then
    insert into salon_pieces (jeweler_id, code, name, description, price_cents, currency, buy_url, metal, stones, carats, treatments, origin, report, measures, delivery, in_sample)
    values (v, v_code, btrim(p ->> 'name'), nullif(p ->> 'description', ''), nullif(p ->> 'price_cents', '')::bigint, coalesce(nullif(p ->> 'currency', ''), 'EUR'),
            nullif(p ->> 'buy_url', ''), nullif(p ->> 'metal', ''), nullif(p ->> 'stones', ''), nullif(p ->> 'carats', ''), nullif(p ->> 'treatments', ''),
            nullif(p ->> 'origin', ''), nullif(p ->> 'report', ''), nullif(p ->> 'measures', ''), nullif(p ->> 'delivery', ''), coalesce((p ->> 'in_sample')::boolean, true))
    returning id into v_id;
  else
    update salon_pieces set code = v_code, name = btrim(p ->> 'name'), description = nullif(p ->> 'description', ''), price_cents = nullif(p ->> 'price_cents', '')::bigint,
      currency = coalesce(nullif(p ->> 'currency', ''), 'EUR'), buy_url = nullif(p ->> 'buy_url', ''), metal = nullif(p ->> 'metal', ''), stones = nullif(p ->> 'stones', ''),
      carats = nullif(p ->> 'carats', ''), treatments = nullif(p ->> 'treatments', ''), origin = nullif(p ->> 'origin', ''), report = nullif(p ->> 'report', ''),
      measures = nullif(p ->> 'measures', ''), delivery = nullif(p ->> 'delivery', ''), in_sample = coalesce((p ->> 'in_sample')::boolean, true), updated_at = now()
     where id = v_id and jeweler_id = v;
    if not found then raise exception 'Pezzo non trovato'; end if;
  end if;
  if f is not null then
    insert into salon_piece_photos (piece_id, data) values (v_id, f) on conflict (piece_id) do update set data = excluded.data, updated_at = now();
  elsif coalesce((p ->> 'photo_remove')::boolean, false) then delete from salon_piece_photos where piece_id = v_id;
  end if;
  return v_id;
exception when unique_violation then raise exception 'Codice già usato per un altro pezzo';
end $$;

create or replace function public.salon_piece_remove(p_token text, p_id uuid) returns boolean language plpgsql security definer set search_path = public as $$
declare v uuid := _salon_jeweler(p_token);
begin
  update salon_pieces set active = false, updated_at = now() where id = p_id and jeweler_id = v;   -- resta per le vendite già registrate
  return found;
end $$;

create or replace function public.salon_piece_photo(p_token text, p_id uuid) returns text language plpgsql stable security definer set search_path = public as $$
declare v uuid := _salon_jeweler(p_token);
begin
  return (select f.data from salon_piece_photos f join salon_pieces p on p.id = f.piece_id where p.id = p_id and p.jeweler_id = v);
end $$;

-- crea o modifica un Salon: dettagli, hostess, collezione, dono. Per crearlo serve la dichiarazione del seller.
create or replace function public.salon_save(p_token text, s jsonb) returns uuid language plpgsql security definer set search_path = public as $$
declare v uuid := _salon_jeweler(p_token); v_id uuid := nullif(s ->> 'id', '')::uuid; v_h uuid := nullif(s ->> 'hostess_id', '')::uuid;
  v_start timestamptz := (s ->> 'starts_at')::timestamptz; v_until timestamptz := coalesce(nullif(s ->> 'catalog_until', '')::timestamptz, (s ->> 'starts_at')::timestamptz + interval '7 days');
  it jsonb; v_pos int := 0; v_old salons; v_new salons;
begin
  if v_start is null then raise exception 'Data e ora obbligatorie'; end if;
  -- hostess: una della rubrica o una nuova
  if v_h is not null then
    if not exists (select 1 from salon_hostesses where id = v_h and jeweler_id = v) then raise exception 'Hostess non trovata'; end if;
  elsif nullif(btrim(coalesce(s ->> 'hostess_name', '')), '') is not null then
    insert into salon_hostesses (jeweler_id, name, email) values (v, btrim(s ->> 'hostess_name'), nullif(lower(btrim(coalesce(s ->> 'hostess_email', ''))), ''))
    on conflict (jeweler_id, lower(email)) where email is not null do update set name = excluded.name
    returning id into v_h;
  end if;
  if v_id is null then
    if not coalesce((s ->> 'declared')::boolean, false) then raise exception 'Serve la dichiarazione del seller'; end if;
    insert into salons (jeweler_id, name, description, starts_at, tz, lang, currency, max_guests, catalog_until, hostess_id, invite_until,
      gift_kind, gift_percent, gift_fixed_cents, gift_min_cents, gift_max_cents, gift_excluded, followup, declared_at, declaration_version)
    values (v, btrim(s ->> 'name'), nullif(s ->> 'description', ''), v_start, coalesce(nullif(s ->> 'tz', ''), 'Europe/Rome'), coalesce(nullif(s ->> 'lang', ''), 'en'),
      coalesce(nullif(s ->> 'currency', ''), 'EUR'), nullif(s ->> 'max_guests', '')::int, v_until, v_h, v_start + interval '1 day',
      coalesce(nullif(s ->> 'gift_kind', ''), 'percent'), nullif(s ->> 'gift_percent', '')::numeric, nullif(s ->> 'gift_fixed_cents', '')::bigint,
      nullif(s ->> 'gift_min_cents', '')::bigint, nullif(s ->> 'gift_max_cents', '')::bigint,
      coalesce((select array_agg(x::uuid) from jsonb_array_elements_text(coalesce(s -> 'gift_excluded', '[]')) x), '{}'),
      coalesce((s ->> 'followup')::boolean, true), now(), coalesce(nullif(s ->> 'declaration_version', ''), '0.1-bozza-2026-11-28'))
    returning id into v_id;
    insert into salon_audit (salon_id, jeweler_id, actor, action, detail) values (v_id, v, 'seller', 'created', jsonb_build_object('declaration', s ->> 'declaration_version'));
  else
    select * into v_old from salons where id = v_id and jeweler_id = v for update;
    if v_old.id is null then raise exception 'Salon non trovato'; end if;
    update salons set name = btrim(s ->> 'name'), description = nullif(s ->> 'description', ''), starts_at = v_start, tz = coalesce(nullif(s ->> 'tz', ''), tz),
      lang = coalesce(nullif(s ->> 'lang', ''), lang), currency = coalesce(nullif(s ->> 'currency', ''), currency), max_guests = nullif(s ->> 'max_guests', '')::int,
      catalog_until = v_until, hostess_id = v_h, invite_until = greatest(invite_until, v_start + interval '1 day'),
      host_accepted_at = case when hostess_id is distinct from v_h then null else host_accepted_at end,
      gift_kind = coalesce(nullif(s ->> 'gift_kind', ''), gift_kind), gift_percent = nullif(s ->> 'gift_percent', '')::numeric,
      gift_fixed_cents = nullif(s ->> 'gift_fixed_cents', '')::bigint, gift_min_cents = nullif(s ->> 'gift_min_cents', '')::bigint,
      gift_max_cents = nullif(s ->> 'gift_max_cents', '')::bigint,
      gift_excluded = coalesce((select array_agg(x::uuid) from jsonb_array_elements_text(coalesce(s -> 'gift_excluded', '[]')) x), '{}'),
      followup = coalesce((s ->> 'followup')::boolean, followup), updated_at = now()
     where id = v_id;
    -- se cambiano le regole del dono, la hostess le deve riaccettare
    select * into v_new from salons where id = v_id;
    if v_old.gift_kind is distinct from v_new.gift_kind or v_old.gift_percent is distinct from v_new.gift_percent
       or v_old.gift_fixed_cents is distinct from v_new.gift_fixed_cents or v_old.gift_min_cents is distinct from v_new.gift_min_cents
       or v_old.gift_max_cents is distinct from v_new.gift_max_cents or v_old.gift_excluded is distinct from v_new.gift_excluded then
      update salons set host_accepted_at = null where id = v_id;
    end if;
  end if;
  if s ? 'items' then
    delete from salon_items where salon_id = v_id;
    for it in select * from jsonb_array_elements(s -> 'items') loop
      if nullif(it ->> 'event_price_cents', '')::bigint > (select price_cents from salon_pieces where id = (it ->> 'piece_id')::uuid and jeweler_id = v) then
        raise exception 'Il prezzo riservato all''evento non può superare il prezzo di listino' using errcode = '22023';
      end if;
      insert into salon_items (salon_id, piece_id, event_price_cents, position)
      select v_id, p.id, nullif(it ->> 'event_price_cents', '')::bigint, v_pos from salon_pieces p where p.id = (it ->> 'piece_id')::uuid and p.jeweler_id = v and p.active
      on conflict do nothing;
      v_pos := v_pos + 1;
    end loop;
  end if;
  return v_id;
end $$;

create or replace function public.salon_list(p_token text) returns jsonb language plpgsql stable security definer set search_path = public as $$
declare v uuid := _salon_jeweler(p_token);
begin
  return jsonb_build_object(
    'salons', coalesce((select jsonb_agg(jsonb_build_object('id', s.id, 'name', s.name, 'starts_at', s.starts_at, 'tz', s.tz, 'status', s.status,
        'hostess', h.name, 'host_accepted', s.host_accepted_at is not null,
        'guests', (select count(*) from salon_guests g where g.salon_id = s.id and g.status = 'approved' and g.rsvp = 'yes'),
        'pending', (select count(*) from salon_guests g where g.salon_id = s.id and g.status = 'pending'),
        'sales_cents', (select coalesce(sum(amount_cents - refunded_cents), 0) from salon_sales x where x.salon_id = s.id),
        'questions', (select count(*) from salon_questions q where q.salon_id = s.id and q.done_at is null),
        'currency', s.currency) order by s.starts_at desc)
      from salons s left join salon_hostesses h on h.id = s.hostess_id where s.jeweler_id = v), '[]'::jsonb),
    'hostesses', coalesce((select jsonb_agg(jsonb_build_object('id', h.id, 'name', h.name, 'email', h.email,
        'salons', (select count(*) from salons s where s.hostess_id = h.id and s.status <> 'cancelled')) order by h.name)
      from salon_hostesses h where h.jeweler_id = v), '[]'::jsonb));
end $$;

create or replace function public.salon_detail(p_token text, p_salon uuid) returns jsonb language plpgsql stable security definer set search_path = public as $$
declare v uuid := _salon_jeweler(p_token); s salons; h salon_hostesses;
begin
  select * into s from salons where id = p_salon and jeweler_id = v;
  if s.id is null then raise exception 'Salon non trovato'; end if;
  select * into h from salon_hostesses where id = s.hostess_id;
  return to_jsonb(s) - 'jeweler_id' || jsonb_build_object(
    'hostess', case when h.id is null then null else jsonb_build_object('id', h.id, 'name', h.name, 'email', h.email) end,
    'items', coalesce((select jsonb_agg(_salon_piece_json(p, i.event_price_cents, false) || jsonb_build_object('wishes', (select count(*) from salon_wishlist w where w.salon_id = s.id and w.piece_id = p.id)) order by i.position)
               from salon_items i join salon_pieces p on p.id = i.piece_id where i.salon_id = s.id), '[]'::jsonb),
    'guests', coalesce((select jsonb_agg(jsonb_build_object('user_id', g.user_id, 'name', g.name, 'email', u.email, 'status', g.status, 'rsvp', g.rsvp,
               'followup_ok', g.followup_ok, 'created_at', g.created_at,
               -- la wishlist della singola invitata solo se lei ha scelto di condividerla (brief, 14)
               'wishlist', case when g.share_wishlist then (select jsonb_agg(p.name order by w.created_at) from salon_wishlist w join salon_pieces p on p.id = w.piece_id where w.salon_id = s.id and w.user_id = g.user_id) end)
               order by g.created_at) from salon_guests g join auth.users u on u.id = g.user_id where g.salon_id = s.id), '[]'::jsonb),
    'guest_list', coalesce((select jsonb_agg(email order by email) from salon_guest_list where salon_id = s.id), '[]'::jsonb),
    'sales', coalesce((select jsonb_agg(jsonb_build_object('id', x.id, 'piece_id', x.piece_id, 'piece', p.name, 'order_ref', x.order_ref, 'amount_cents', x.amount_cents,
               'currency', x.currency, 'method', x.method, 'sold_at', x.sold_at, 'eligible', x.eligible, 'refunded_cents', x.refunded_cents, 'note', x.note,
               'after_event', x.sold_at > s.starts_at + interval '12 hours', 'source', x.source) order by x.sold_at desc)
               from salon_sales x left join salon_pieces p on p.id = x.piece_id where x.salon_id = s.id), '[]'::jsonb),
    'questions', coalesce((select jsonb_agg(jsonb_build_object('id', q.id, 'body', q.body, 'piece', p.name, 'name', g.name, 'email', u.email, 'created_at', q.created_at, 'done', q.done_at is not null) order by q.created_at desc)
               from salon_questions q left join salon_pieces p on p.id = q.piece_id left join salon_guests g on g.salon_id = q.salon_id and g.user_id = q.user_id
               join auth.users u on u.id = q.user_id where q.salon_id = s.id), '[]'::jsonb),
    'wish_total_cents', (select coalesce(sum(coalesce(i.event_price_cents, p.price_cents, 0)), 0) from salon_wishlist w join salon_items i on i.salon_id = w.salon_id and i.piece_id = w.piece_id
               join salon_pieces p on p.id = w.piece_id where w.salon_id = s.id),
    'gift', _salon_gift(s.id));
end $$;

create or replace function public.salon_set_status(p_token text, p_salon uuid, p_status text) returns boolean language plpgsql security definer set search_path = public as $$
declare v uuid := _salon_jeweler(p_token);
begin
  if p_status not in ('scheduled','done','cancelled') then raise exception 'Stato non valido'; end if;
  update salons set status = p_status, updated_at = now(),
    gift_status = case when p_status = 'cancelled' then 'cancelled' else gift_status end
   where id = p_salon and jeweler_id = v;
  if found then insert into salon_audit (salon_id, jeweler_id, actor, action, detail) values (p_salon, v, 'seller', 'status', jsonb_build_object('status', p_status)); end if;
  return found;
end $$;

-- nuovo link d'invito: il vecchio smette di funzionare subito (revoca)
create or replace function public.salon_invite_reset(p_token text, p_salon uuid, p_days int default null) returns text language plpgsql security definer set search_path = public as $$
declare v uuid := _salon_jeweler(p_token); v_t text := _hex(24);
begin
  update salons set invite_token = v_t, invite_until = greatest(now(), starts_at) + make_interval(days => least(greatest(coalesce(p_days, 1), 0), 30)), updated_at = now()
   where id = p_salon and jeweler_id = v;
  if not found then raise exception 'Salon non trovato'; end if;
  insert into salon_audit (salon_id, jeweler_id, actor, action) values (p_salon, v, 'seller', 'invite_reset');
  return v_t;
end $$;

create or replace function public.salon_guest_decide(p_token text, p_salon uuid, p_user uuid, p_status text) returns boolean language plpgsql security definer set search_path = public as $$
declare v uuid := _salon_jeweler(p_token);
begin
  if p_status not in ('approved','declined','revoked') then raise exception 'Stato non valido'; end if;
  if not exists (select 1 from salons where id = p_salon and jeweler_id = v) then raise exception 'Salon non trovato'; end if;
  update salon_guests set status = p_status, decided_at = now() where salon_id = p_salon and user_id = p_user;
  return found;
end $$;

create or replace function public.salon_guest_list_set(p_token text, p_salon uuid, p_emails text[]) returns integer language plpgsql security definer set search_path = public as $$
declare v uuid := _salon_jeweler(p_token); v_n int;
begin
  if not exists (select 1 from salons where id = p_salon and jeweler_id = v) then raise exception 'Salon non trovato'; end if;
  delete from salon_guest_list where salon_id = p_salon;
  insert into salon_guest_list (salon_id, email)
    select distinct p_salon, lower(btrim(e)) from unnest(coalesce(p_emails, '{}')) e where lower(btrim(e)) ~ '^[^@\s]+@[^@\s]+\.[^@\s]+$' limit 200;
  get diagnostics v_n = row_count;
  -- chi è già in attesa e ora è nella lista entra subito
  update salon_guests g set status = 'approved', decided_at = now() from auth.users u
   where g.salon_id = p_salon and g.status = 'pending' and u.id = g.user_id and lower(u.email) in (select email from salon_guest_list where salon_id = p_salon);
  return v_n;
end $$;

create or replace function public.salon_sale_add(p_token text, p_salon uuid, x jsonb) returns uuid language plpgsql security definer set search_path = public as $$
declare v uuid := _salon_jeweler(p_token); s salons; v_id uuid; v_piece uuid := nullif(x ->> 'piece_id', '')::uuid;
begin
  select * into s from salons where id = p_salon and jeweler_id = v;
  if s.id is null then raise exception 'Salon non trovato'; end if;
  if v_piece is not null and not exists (select 1 from salon_pieces where id = v_piece and jeweler_id = v) then raise exception 'Pezzo non trovato'; end if;
  insert into salon_sales (salon_id, piece_id, order_ref, amount_cents, currency, method, sold_at, eligible, note)
  values (p_salon, v_piece, btrim(x ->> 'order_ref'), (x ->> 'amount_cents')::bigint, coalesce(nullif(x ->> 'currency', ''), s.currency),
          coalesce(nullif(x ->> 'method', ''), 'pos'), coalesce(nullif(x ->> 'sold_at', '')::timestamptz, now()),
          coalesce((x ->> 'eligible')::boolean, true), nullif(x ->> 'note', ''))
  returning id into v_id;
  insert into salon_audit (salon_id, jeweler_id, actor, action, detail) values (p_salon, v, 'seller', 'sale_add', jsonb_build_object('sale', v_id, 'amount', x ->> 'amount_cents'));
  return v_id;
exception when unique_violation then raise exception 'Vendita già registrata con questo numero d''ordine';
end $$;

create or replace function public.salon_sale_update(p_token text, p_sale uuid, p_refunded_cents bigint, p_eligible boolean) returns boolean language plpgsql security definer set search_path = public as $$
declare v uuid := _salon_jeweler(p_token);
begin
  update salon_sales x set refunded_cents = coalesce(p_refunded_cents, x.refunded_cents), eligible = coalesce(p_eligible, x.eligible)
   from salons s where x.id = p_sale and s.id = x.salon_id and s.jeweler_id = v;
  if found then insert into salon_audit (jeweler_id, actor, action, detail) values (v, 'seller', 'sale_update', jsonb_build_object('sale', p_sale, 'refunded', p_refunded_cents, 'eligible', p_eligible)); end if;
  return found;
end $$;

create or replace function public.salon_sale_delete(p_token text, p_sale uuid) returns boolean language plpgsql security definer set search_path = public as $$
declare v uuid := _salon_jeweler(p_token);
begin
  delete from salon_sales x using salons s where x.id = p_sale and s.id = x.salon_id and s.jeweler_id = v;
  if found then insert into salon_audit (jeweler_id, actor, action, detail) values (v, 'seller', 'sale_delete', jsonb_build_object('sale', p_sale)); end if;
  return found;
end $$;

-- stato del dono: lo decide il seller (dopo i resi e il recesso), Uniqaia non garantisce né anticipa niente
create or replace function public.salon_gift_set(p_token text, p_salon uuid, p_status text, p_final_cents bigint, p_note text) returns boolean language plpgsql security definer set search_path = public as $$
declare v uuid := _salon_jeweler(p_token);
begin
  if p_status not in ('pending','confirmed','available','redeemed','cancelled','expired') then raise exception 'Stato non valido'; end if;
  update salons set gift_status = p_status, gift_final_cents = p_final_cents, gift_note = nullif(btrim(coalesce(p_note, '')), ''), updated_at = now()
   where id = p_salon and jeweler_id = v;
  if found then insert into salon_audit (salon_id, jeweler_id, actor, action, detail) values (p_salon, v, 'seller', 'gift', jsonb_build_object('status', p_status, 'final', p_final_cents)); end if;
  return found;
end $$;

create or replace function public.salon_question_done(p_token text, p_id bigint) returns boolean language plpgsql security definer set search_path = public as $$
declare v uuid := _salon_jeweler(p_token);
begin
  update salon_questions q set done_at = coalesce(q.done_at, now()) from salons s where q.id = p_id and s.id = q.salon_id and s.jeweler_id = v;
  return found;
end $$;

-- email alla hostess con il suo link personale (solo se il seller ha scritto la sua email)
create or replace function public.salon_host_email(p_token text, p_salon uuid) returns boolean language plpgsql security definer set search_path = public as $$
declare v uuid := _salon_jeweler(p_token); s salons; h salon_hostesses; j jewelers; v_base text := rtrim(coalesce(_cfg('SITE_BASE'), 'https://uniqaia.com'), '/'); v_id bigint;
begin
  select * into s from salons where id = p_salon and jeweler_id = v;
  select * into h from salon_hostesses where id = s.hostess_id;
  if s.id is null or h.email is null then raise exception 'Manca l''email della hostess'; end if;
  select * into j from jewelers where id = v;
  insert into outbox (template, lang, to_email, data) values ('salon_host', s.lang, lower(h.email), jsonb_build_object(
    'hostess', h.name, 'seller', j.name, 'salon', s.name, 'at', to_char(s.starts_at at time zone 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS"Z"'), 'tz', s.tz,
    'url', v_base || '/salon/?h=' || s.host_token || '&lang=' || s.lang)) returning id into v_id;
  insert into salon_followups (salon_id, user_id, step, outbox_id)
    select s.id, u.id, 'host', v_id from auth.users u where lower(u.email) = lower(h.email) on conflict do nothing;
  perform _poke_mailer();
  return true;
end $$;

-- ============================================================ hostess (link personale)
create or replace function public.host_view(p_token text) returns jsonb language plpgsql stable security definer set search_path = public as $$
declare s salons; h salon_hostesses; j jewelers; v_after boolean; v_base text := rtrim(coalesce(_cfg('SITE_BASE'), 'https://uniqaia.com'), '/');
begin
  if not _salon_on() then raise exception 'salon off'; end if;
  select * into s from salons where host_token = p_token and length(p_token) = 48;
  if s.id is null then return null; end if;
  select * into h from salon_hostesses where id = s.hostess_id;
  select * into j from jewelers where id = s.jeweler_id;
  -- i totali solo dopo l'evento, così non si capisce chi ha comprato cosa durante la serata (brief, 16)
  v_after := s.status = 'done' or now() > s.starts_at + interval '12 hours';
  return jsonb_build_object('name', s.name, 'description', s.description, 'starts_at', s.starts_at, 'tz', s.tz, 'lang', s.lang, 'status', s.status,
    'seller', j.name, 'hostess', h.name, 'accepted', s.host_accepted_at is not null, 'show_name', s.host_show_name,
    'gift_kind', s.gift_kind, 'gift_percent', s.gift_percent, 'gift_fixed_cents', s.gift_fixed_cents, 'gift_min_cents', s.gift_min_cents,
    'gift_max_cents', s.gift_max_cents, 'currency', s.currency, 'excluded', cardinality(s.gift_excluded),
    'invite_url', case when s.host_accepted_at is not null and s.status = 'scheduled' then v_base || '/salon/?i=' || s.invite_token end,
    'invite_until', s.invite_until,
    'confirmed', (select count(*) from salon_guests g where g.salon_id = s.id and g.status = 'approved' and g.rsvp = 'yes'),
    'max_guests', s.max_guests,
    'pending', case when s.host_accepted_at is not null then coalesce((select jsonb_agg(jsonb_build_object('user_id', g.user_id, 'name', g.name) order by g.created_at)
                 from salon_guests g where g.salon_id = s.id and g.status = 'pending'), '[]'::jsonb) else '[]'::jsonb end,
    'gift', case when v_after then _salon_gift(s.id) - 'eligible_cents' else jsonb_build_object('status', s.gift_status) end,
    'after', v_after);
end $$;

create or replace function public.host_accept(p_token text, p_show_name boolean) returns boolean language plpgsql security definer set search_path = public as $$
begin
  if not _salon_on() then raise exception 'salon off'; end if;
  update salons set host_accepted_at = coalesce(host_accepted_at, now()), host_show_name = coalesce(p_show_name, true), updated_at = now()
   where host_token = p_token and length(p_token) = 48 and status = 'scheduled';
  if found then insert into salon_audit (salon_id, actor, action) select id, 'hostess', 'accepted' from salons where host_token = p_token; end if;
  return found;
end $$;

-- la hostess approva le amiche che conosce (vede solo il nome che ciascuna ha scritto)
create or replace function public.host_decide(p_token text, p_user uuid, p_status text) returns boolean language plpgsql security definer set search_path = public as $$
declare s salons;
begin
  if not _salon_on() then raise exception 'salon off'; end if;
  if p_status not in ('approved','declined') then raise exception 'Stato non valido'; end if;
  select * into s from salons where host_token = p_token and length(p_token) = 48 and host_accepted_at is not null;
  if s.id is null then raise exception 'Link non valido'; end if;
  update salon_guests set status = p_status, decided_at = now() where salon_id = s.id and user_id = p_user and status = 'pending';
  return found;
end $$;

-- ============================================================ invitata (email verificata)
-- Quello che si vede dal link d'invito prima di entrare: nome dell'evento, data, gioielliere, nome della hostess se lei vuole. Niente indirizzo, niente catalogo.
create or replace function public.salon_peek(p_invite text) returns jsonb language plpgsql stable security definer set search_path = public as $$
declare s salons; h salon_hostesses; j jewelers;
begin
  if not _salon_on() or length(coalesce(p_invite, '')) <> 24 then return null; end if;
  select * into s from salons where invite_token = p_invite;
  if s.id is null then return null; end if;
  select * into h from salon_hostesses where id = s.hostess_id;
  select * into j from jewelers where id = s.jeweler_id;
  return jsonb_build_object('id', s.id, 'name', s.name, 'description', s.description, 'starts_at', s.starts_at, 'tz', s.tz, 'lang', s.lang, 'seller', j.name,
    'hostess', case when s.host_show_name then h.name end,
    'open', s.status = 'scheduled' and s.host_accepted_at is not null and now() <= s.invite_until,
    'reason', case when s.status = 'cancelled' then 'cancelled' when now() > s.invite_until then 'expired' when s.host_accepted_at is null then 'not_ready' end);
end $$;

create or replace function public.salon_join(p_invite text, p_name text, p_rsvp text, p_followup boolean) returns jsonb language plpgsql security definer set search_path = public as $$
declare v_uid uuid := auth.uid(); s salons; u auth.users; g salon_guests; v_n int;
begin
  if not _salon_on() then raise exception 'salon off'; end if;
  if v_uid is null then raise exception 'login required' using errcode = '28000'; end if;
  select * into u from auth.users where id = v_uid;
  if u.email_confirmed_at is null then raise exception 'email not verified' using errcode = '28000'; end if;
  select * into s from salons where invite_token = p_invite and length(p_invite) = 24 for update;
  if s.id is null or s.status <> 'scheduled' or now() > s.invite_until or s.host_accepted_at is null then raise exception 'invite closed'; end if;
  select * into g from salon_guests where salon_id = s.id and user_id = v_uid;
  if g.salon_id is null then
    select count(*) into v_n from salon_guests where salon_id = s.id and status in ('pending','approved');
    if s.max_guests is not null and v_n >= s.max_guests then raise exception 'salon full'; end if;
    insert into salon_guests (salon_id, user_id, name, status, rsvp, followup_ok)
    values (s.id, v_uid, nullif(btrim(coalesce(p_name, '')), ''),
            case when exists (select 1 from salon_guest_list l where l.salon_id = s.id and l.email = lower(u.email)) then 'approved' else 'pending' end,
            case when p_rsvp = 'no' then 'no' else 'yes' end, coalesce(p_followup, false))
    returning * into g;
    perform _ensure_profile(v_uid);
  elsif g.status in ('declined','revoked') then
    raise exception 'invite closed';
  else
    update salon_guests set name = coalesce(nullif(btrim(coalesce(p_name, '')), ''), name), rsvp = case when p_rsvp = 'no' then 'no' else 'yes' end,
      followup_ok = coalesce(p_followup, followup_ok) where salon_id = s.id and user_id = v_uid returning * into g;
  end if;
  return jsonb_build_object('salon', s.id, 'status', g.status, 'rsvp', g.rsvp);
end $$;

-- l'invitata con l'accesso approvato e il catalogo ancora aperto
create or replace function public._salon_guest_ok(p_salon uuid) returns boolean language sql stable security definer set search_path = public as $$
  select _salon_on() and exists (select 1 from salon_guests g join salons s on s.id = g.salon_id
     where g.salon_id = p_salon and g.user_id = auth.uid() and g.status = 'approved' and s.status <> 'cancelled' and now() <= s.catalog_until) $$;

create or replace function public.salon_mine() returns jsonb language plpgsql stable security definer set search_path = public as $$
declare v_uid uuid := auth.uid();
begin
  if v_uid is null then raise exception 'login required' using errcode = '28000'; end if;
  if not _salon_on() then return '[]'::jsonb; end if;
  return coalesce((select jsonb_agg(jsonb_build_object('id', s.id, 'name', s.name, 'starts_at', s.starts_at, 'tz', s.tz, 'seller', j.name,
      'status', g.status, 'rsvp', g.rsvp, 'salon_status', s.status, 'open', s.status <> 'cancelled' and now() <= s.catalog_until,
      'catalog_until', s.catalog_until, 'followup_ok', g.followup_ok, 'share_wishlist', g.share_wishlist,
      'wishes', (select count(*) from salon_wishlist w where w.salon_id = s.id and w.user_id = v_uid)) order by s.starts_at desc)
    from salon_guests g join salons s on s.id = g.salon_id join jewelers j on j.id = s.jeweler_id where g.user_id = v_uid), '[]'::jsonb);
end $$;

create or replace function public.salon_catalog(p_salon uuid) returns jsonb language plpgsql stable security definer set search_path = public as $$
declare s salons; j jewelers; g salon_guests;
begin
  if auth.uid() is null then raise exception 'login required' using errcode = '28000'; end if;
  select * into g from salon_guests where salon_id = p_salon and user_id = auth.uid();
  select * into s from salons where id = p_salon;
  if g.salon_id is null or not _salon_guest_ok(p_salon) then
    return jsonb_build_object('access', case when g.status = 'approved' then 'closed' else coalesce(g.status, 'none') end, 'name', case when g.salon_id is not null then s.name end,
      'closed', s.id is not null and (s.status = 'cancelled' or now() > s.catalog_until));
  end if;
  select * into j from jewelers where id = s.jeweler_id;
  return jsonb_build_object('access', 'approved', 'id', s.id, 'name', s.name, 'description', s.description, 'starts_at', s.starts_at, 'tz', s.tz,
    'catalog_until', s.catalog_until, 'currency', s.currency, 'status', s.status,
    'seller', jsonb_build_object('name', j.name, 'slug', j.slug, 'city', j.city, 'website', j.website, 'shop_url', j.shop_url),
    -- l'esistenza del dono della hostess si dice sempre alle invitate (brief, 9 step 4)
    'gift_notice', s.gift_kind <> 'none' and s.hostess_id is not null,
    'followup_ok', g.followup_ok, 'share_wishlist', g.share_wishlist, 'name_me', g.name,
    'items', coalesce((select jsonb_agg(_salon_piece_json(p, i.event_price_cents, exists (select 1 from salon_wishlist w where w.salon_id = s.id and w.user_id = auth.uid() and w.piece_id = p.id)) order by i.position)
               from salon_items i join salon_pieces p on p.id = i.piece_id where i.salon_id = s.id), '[]'::jsonb));
end $$;

create or replace function public.salon_photo(p_salon uuid, p_piece uuid) returns text language plpgsql stable security definer set search_path = public as $$
begin
  if not _salon_guest_ok(p_salon) then return null; end if;
  return (select f.data from salon_piece_photos f join salon_items i on i.piece_id = f.piece_id where i.salon_id = p_salon and f.piece_id = p_piece);
end $$;

-- QR e ricerca a mano: dal codice al pezzo, solo dentro un Salon a cui la persona ha accesso
create or replace function public.salon_find(p_salon uuid, p_code text) returns uuid language plpgsql stable security definer set search_path = public as $$
begin
  if not _salon_guest_ok(p_salon) then return null; end if;
  return (select p.id from salon_items i join salon_pieces p on p.id = i.piece_id where i.salon_id = p_salon and p.code = upper(btrim(p_code)));
end $$;

create or replace function public.salon_wish(p_salon uuid, p_piece uuid, p_on boolean) returns boolean language plpgsql security definer set search_path = public as $$
begin
  if not _salon_guest_ok(p_salon) then raise exception 'no access'; end if;
  if not exists (select 1 from salon_items where salon_id = p_salon and piece_id = p_piece) then raise exception 'no access'; end if;
  if p_on then insert into salon_wishlist (salon_id, user_id, piece_id) values (p_salon, auth.uid(), p_piece) on conflict do nothing;
  else delete from salon_wishlist where salon_id = p_salon and user_id = auth.uid() and piece_id = p_piece; end if;
  return p_on;
end $$;

create or replace function public.salon_ask(p_salon uuid, p_piece uuid, p_body text) returns boolean language plpgsql security definer set search_path = public as $$
begin
  if not _salon_guest_ok(p_salon) then raise exception 'no access'; end if;
  if (select count(*) from salon_questions where salon_id = p_salon and user_id = auth.uid() and created_at > now() - interval '1 hour') >= 10 then raise exception 'too many'; end if;
  insert into salon_questions (salon_id, user_id, piece_id, body)
    values (p_salon, auth.uid(), (select piece_id from salon_items where salon_id = p_salon and piece_id = p_piece), btrim(p_body));
  return true;
end $$;

create or replace function public.salon_prefs(p_salon uuid, p_followup boolean, p_share boolean) returns boolean language plpgsql security definer set search_path = public as $$
begin
  if auth.uid() is null then raise exception 'login required' using errcode = '28000'; end if;
  update salon_guests set followup_ok = coalesce(p_followup, followup_ok), share_wishlist = coalesce(p_share, share_wishlist)
   where salon_id = p_salon and user_id = auth.uid();
  return found;
end $$;

create or replace function public.salon_leave(p_salon uuid) returns boolean language plpgsql security definer set search_path = public as $$
begin
  if auth.uid() is null then raise exception 'login required' using errcode = '28000'; end if;
  delete from salon_wishlist where salon_id = p_salon and user_id = auth.uid();
  delete from salon_guests where salon_id = p_salon and user_id = auth.uid();
  return found;
end $$;

-- ============================================================ email dopo l'evento (solo con il consenso, brief 17)
-- Grazie la mattina dopo alle 9 (fuso del Salon); la wishlist dopo 24 ore, solo se non è vuota. Un'email per passo e per persona.
create or replace function public.salon_followups_run() returns integer language plpgsql security definer set search_path = public as $$
declare r record; v_n int := 0; v_id bigint; v_base text := rtrim(coalesce(_cfg('SITE_BASE'), 'https://uniqaia.com'), '/'); v_items jsonb;
begin
  if not _salon_on() then return 0; end if;
  for r in
    select s.id sid, s.name, s.starts_at, s.tz, s.currency, s.host_show_name, h.name hostess, j.name seller, g.user_id, u.email, p.lang, p.unsub_token,
           ((date_trunc('day', s.starts_at at time zone s.tz) + interval '1 day 9 hours') at time zone s.tz) thanks_at
      from salons s join jewelers j on j.id = s.jeweler_id left join salon_hostesses h on h.id = s.hostess_id
      join salon_guests g on g.salon_id = s.id and g.status = 'approved' and g.rsvp = 'yes' and g.followup_ok
      join auth.users u on u.id = g.user_id and u.email_confirmed_at is not null and coalesce(u.email, '') <> ''
      join viewer_profiles p on p.user_id = g.user_id and p.reminders
     where s.followup and s.status <> 'cancelled' and s.starts_at < now() and s.starts_at > now() - interval '10 days'
  loop
    if now() >= r.thanks_at then
      insert into salon_followups (salon_id, user_id, step) values (r.sid, r.user_id, 'thanks') on conflict do nothing;
      if found then
        insert into outbox (template, lang, to_email, data) values ('salon_thanks', r.lang, lower(r.email), jsonb_build_object(
          'salon', r.name, 'seller', r.seller, 'hostess', case when r.host_show_name then r.hostess end,
          'url', v_base || '/salon/?s=' || r.sid || '&lang=' || r.lang,
          'off', v_base || '/me/?off=' || r.unsub_token || '&lang=' || r.lang, 'off_all', v_base || '/me/?off=' || r.unsub_token || '&lang=' || r.lang))
        returning id into v_id;
        update salon_followups set outbox_id = v_id where salon_id = r.sid and user_id = r.user_id and step = 'thanks';
        v_n := v_n + 1;
      end if;
    end if;
    if now() >= r.starts_at + interval '24 hours' and exists (select 1 from salon_followups f where f.salon_id = r.sid and f.user_id = r.user_id and f.step = 'thanks') then
      -- solo i pezzi ancora in catalogo e non già comprati in questo Salon (vendita registrata su quel pezzo)
      select jsonb_agg(jsonb_build_object('name', p.name, 'price_cents', coalesce(i.event_price_cents, p.price_cents), 'currency', p.currency) order by w.created_at) into v_items
        from salon_wishlist w join salon_items i on i.salon_id = w.salon_id and i.piece_id = w.piece_id join salon_pieces p on p.id = w.piece_id and p.active
       where w.salon_id = r.sid and w.user_id = r.user_id
         and not exists (select 1 from salon_sales x where x.salon_id = r.sid and x.piece_id = w.piece_id and x.refunded_cents < x.amount_cents);
      if v_items is not null then
        insert into salon_followups (salon_id, user_id, step) values (r.sid, r.user_id, 'wishlist') on conflict do nothing;
        if found then
          insert into outbox (template, lang, to_email, data) values ('salon_wishlist', r.lang, lower(r.email), jsonb_build_object(
            'salon', r.name, 'seller', r.seller, 'hostess', case when r.host_show_name then r.hostess end, 'items', v_items,
            'url', v_base || '/salon/?s=' || r.sid || '&lang=' || r.lang,
            'off', v_base || '/me/?off=' || r.unsub_token || '&lang=' || r.lang, 'off_all', v_base || '/me/?off=' || r.unsub_token || '&lang=' || r.lang))
          returning id into v_id;
          update salon_followups set outbox_id = v_id where salon_id = r.sid and user_id = r.user_id and step = 'wishlist';
          v_n := v_n + 1;
        end if;
      end if;
    end if;
  end loop;
  if v_n > 0 then perform _poke_mailer(); end if;
  return v_n;
end $$;

-- candidatura: con quali canali vuole lavorare il seller (anche solo Private Salon, senza dirette)
create or replace function public.account_set_channels(p_channels text[]) returns boolean language plpgsql security definer set search_path = public as $$
begin
  if auth.uid() is null then raise exception 'login required' using errcode = '28000'; end if;
  update applications set channels = coalesce((select array_agg(distinct c order by c) from unnest(p_channels) c where c in ('live','salon')), '{live}')
   where id = (select id from applications where user_id = auth.uid() order by created_at desc limit 1);
  return found;
end $$;

-- ============================================================ permessi
revoke all on function public._salon_on(), public._salon_jeweler(text), public._hex(int), public._salon_gift(uuid), public._salon_piece_json(salon_pieces, bigint, boolean),
  public._salon_guest_ok(uuid), public.salon_followups_run() from public, anon, authenticated;
revoke all on function public.salon_join(text, text, text, boolean), public.salon_mine(), public.salon_catalog(uuid), public.salon_photo(uuid, uuid), public.salon_find(uuid, text),
  public.salon_wish(uuid, uuid, boolean), public.salon_ask(uuid, uuid, text), public.salon_prefs(uuid, boolean, boolean), public.salon_leave(uuid),
  public.account_set_channels(text[]) from public, anon;
grant execute on function public.salon_join(text, text, text, boolean), public.salon_mine(), public.salon_catalog(uuid), public.salon_photo(uuid, uuid), public.salon_find(uuid, text),
  public.salon_wish(uuid, uuid, boolean), public.salon_ask(uuid, uuid, text), public.salon_prefs(uuid, boolean, boolean), public.salon_leave(uuid),
  public.account_set_channels(text[]) to authenticated;
-- seller (con il token) e hostess (con il suo link): anche senza account
grant execute on function public.salon_me(text), public.salon_pieces_list(text), public.salon_piece_save(text, jsonb), public.salon_piece_remove(text, uuid), public.salon_piece_photo(text, uuid),
  public.salon_save(text, jsonb), public.salon_list(text), public.salon_detail(text, uuid), public.salon_set_status(text, uuid, text), public.salon_invite_reset(text, uuid, int),
  public.salon_guest_decide(text, uuid, uuid, text), public.salon_guest_list_set(text, uuid, text[]), public.salon_sale_add(text, uuid, jsonb), public.salon_sale_update(text, uuid, bigint, boolean),
  public.salon_sale_delete(text, uuid), public.salon_gift_set(text, uuid, text, bigint, text), public.salon_question_done(text, bigint), public.salon_host_email(text, uuid),
  public.host_view(text), public.host_accept(text, boolean), public.host_decide(text, uuid, text), public.salon_peek(text) to anon, authenticated;

-- ogni 15 minuti
select cron.schedule('salon-followup', '*/15 * * * *', 'select public.salon_followups_run()');
