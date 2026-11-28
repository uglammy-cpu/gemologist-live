-- 28/11/2026 · The Private Salon, fase 3: Seller Studio, Hostess Lounge, My Jewelry Salon (brief «Phase 3», parti C–G e H)
-- Si applica DOPO 2026-11-28_private_salon.sql, lo stesso giorno, solo con l'OK di Elena. Rieseguibile, non distruttiva:
-- aggiunge colonne e tabelle, allarga due vincoli, ridefinisce funzioni. Nessun dato cancellato.
-- Interruttore: lo stesso app_config.PRIVATE_SALON_ON. Uniqaia non incassa, il dono è solo in gioielli e lo paga il seller.

-- ============================================================ colonne nuove
alter table public.salons drop constraint if exists salons_status_check;
alter table public.salons add constraint salons_status_check check (status in ('draft','scheduled','done','cancelled'));   -- bozze (brief, 17)
alter table public.salons alter column declared_at drop not null;           -- la dichiarazione serve per attivare, non per la bozza
alter table public.salons alter column declaration_version drop not null;
alter table public.salons drop constraint if exists salons_gift_status_check;
alter table public.salons add constraint salons_gift_status_check check (gift_status in ('pending','to_verify','confirmed','available','redeemed','cancelled','expired'));
alter table public.salons add column if not exists gift_expires_at timestamptz;                      -- scadenza del dono
alter table public.salons add column if not exists followup_steps jsonb not null default '{"thanks": true, "wishlist": true}'::jsonb;
alter table public.salons add column if not exists duplicated_from uuid;
alter table public.salon_pieces add column if not exists available boolean not null default true;   -- disponibilità (wishlist e follow-up)
alter table public.salon_pieces add column if not exists source_piece_id uuid;                      -- pezzo importato da una diretta
alter table public.salon_sales add column if not exists guest_user_id uuid references auth.users(id) on delete set null;   -- cliente, se serve e se è un'invitata
alter table public.salon_sales add column if not exists status text not null default 'registered';
alter table public.salon_sales drop constraint if exists salon_sales_status_ok;
alter table public.salon_sales add constraint salon_sales_status_ok check (status in ('registered','cancelled'));
alter table public.salon_sales add column if not exists eligible_cents bigint;                      -- importo ammissibile per il dono, se diverso dall'importo
alter table public.salon_sales drop constraint if exists salon_sales_eligible_ok;
alter table public.salon_sales add constraint salon_sales_eligible_ok check (eligible_cents is null or (eligible_cents >= 0 and eligible_cents <= amount_cents));
alter table public.salon_hostesses add column if not exists status text not null default 'active';
alter table public.salon_hostesses drop constraint if exists salon_hostesses_status_ok;
alter table public.salon_hostesses add constraint salon_hostesses_status_ok check (status in ('active','paused'));

-- ============================================================ tabelle nuove
create table if not exists public.salon_collections (          -- collezioni riutilizzabili del catalogo privato
  id uuid primary key default gen_random_uuid(),
  jeweler_id uuid not null references public.jewelers(id) on delete cascade,
  name text not null check (length(btrim(name)) between 1 and 80),
  created_at timestamptz not null default now()
);
create table if not exists public.salon_collection_items (
  collection_id uuid not null references public.salon_collections(id) on delete cascade,
  piece_id uuid not null references public.salon_pieces(id) on delete cascade,
  position int not null default 0,
  primary key (collection_id, piece_id)
);
create table if not exists public.salon_requests (             -- «Vorresti organizzare il tuo Private Salon?»: arriva solo al gioielliere già conosciuto
  id bigserial primary key,
  jeweler_id uuid not null references public.jewelers(id) on delete cascade,
  user_id uuid not null references auth.users(id) on delete cascade,
  from_salon_id uuid references public.salons(id) on delete set null,
  note text check (length(note) <= 500),
  status text not null default 'new' check (status in ('new','accepted','declined')),
  created_at timestamptz not null default now(),
  decided_at timestamptz
);
create table if not exists public.salon_messages (             -- messaggi della hostess al gioielliere (niente indirizzi)
  id bigserial primary key,
  salon_id uuid not null references public.salons(id) on delete cascade,
  body text not null check (length(btrim(body)) between 1 and 1000),
  created_at timestamptz not null default now(),
  done_at timestamptz
);
create table if not exists public.salon_academy (              -- moduli della Private Salon Academy segnati come letti
  jeweler_id uuid not null references public.jewelers(id) on delete cascade,
  module text not null check (module ~ '^m0[1-9]$'),
  done_at timestamptz not null default now(),
  primary key (jeweler_id, module)
);
create table if not exists public.gem_requests (               -- richieste di servizi gemmologici: le riceve l'amministrazione Uniqaia
  id bigserial primary key,
  jeweler_id uuid not null references public.jewelers(id) on delete cascade,
  kind text not null check (kind in ('private','salon','technical','live','hosting','onsite')),
  salon_id uuid references public.salons(id) on delete set null,
  message text not null check (length(btrim(message)) between 1 and 2000),
  wanted text check (length(wanted) <= 120),
  status text not null default 'new' check (status in ('new','in_progress','closed')),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
do $$ declare t text; begin
  foreach t in array array['salon_collections','salon_collection_items','salon_requests','salon_messages','salon_academy','gem_requests'] loop
    execute format('alter table public.%I enable row level security', t);
    execute format('revoke all on public.%I from anon, authenticated', t);
  end loop;
end $$;

-- ============================================================ calcoli
-- Dono: sulle vendite registrate (non annullate), importo ammissibile meno i rimborsi, senza i pezzi esclusi
create or replace function public._salon_gift(p_salon uuid) returns jsonb language plpgsql stable security definer set search_path = public as $$
declare s salons; v_tot bigint; v_gift bigint;
begin
  select * into s from salons where id = p_salon;
  select coalesce(sum(greatest(coalesce(x.eligible_cents, x.amount_cents) - x.refunded_cents, 0)), 0) into v_tot from salon_sales x
   where x.salon_id = p_salon and x.eligible and x.status = 'registered' and x.currency = s.currency
     and (x.piece_id is null or not (x.piece_id = any (s.gift_excluded)));
  v_gift := case
    when s.gift_kind = 'none' then 0
    when s.gift_min_cents is not null and v_tot < s.gift_min_cents then 0
    when s.gift_kind = 'fixed' then coalesce(s.gift_fixed_cents, 0)
    else floor(v_tot * coalesce(s.gift_percent, 0) / 100.0)::bigint end;
  if s.gift_max_cents is not null then v_gift := least(v_gift, s.gift_max_cents); end if;
  return jsonb_build_object('eligible_cents', v_tot, 'gift_cents', v_gift, 'currency', s.currency,
    'final_cents', s.gift_final_cents, 'status', s.gift_status, 'expires_at', s.gift_expires_at);
end $$;

create or replace function public._salon_piece_json(p salon_pieces, p_price bigint, p_wish boolean) returns jsonb language sql stable security definer set search_path = public as $$
  select jsonb_build_object('id', p.id, 'code', p.code, 'name', p.name, 'description', p.description,
    'price_cents', coalesce(p_price, p.price_cents), 'list_price_cents', p.price_cents, 'event_price', p_price is not null, 'currency', p.currency,
    'buy_url', p.buy_url, 'metal', p.metal, 'stones', p.stones, 'carats', p.carats, 'treatments', p.treatments, 'origin', p.origin,
    'report', p.report, 'measures', p.measures, 'delivery', p.delivery, 'in_sample', p.in_sample, 'available', p.available,
    'has_photo', exists (select 1 from salon_piece_photos f where f.piece_id = p.id), 'wish', coalesce(p_wish, false)) $$;

-- ============================================================ Salon: bozze, attivazione, duplicazione
create or replace function public.salon_save(p_token text, s jsonb) returns uuid language plpgsql security definer set search_path = public as $$
declare v uuid := _salon_jeweler(p_token); v_id uuid := nullif(s ->> 'id', '')::uuid; v_h uuid := nullif(s ->> 'hostess_id', '')::uuid;
  v_start timestamptz := (s ->> 'starts_at')::timestamptz; v_until timestamptz := coalesce(nullif(s ->> 'catalog_until', '')::timestamptz, (s ->> 'starts_at')::timestamptz + interval '7 days');
  v_decl boolean := coalesce((s ->> 'declared')::boolean, false); v_draft boolean := coalesce((s ->> 'draft')::boolean, false);
  it jsonb; v_pos int := 0; v_old salons; v_new salons;
begin
  if v_start is null then raise exception 'Data e ora obbligatorie'; end if;
  if v_h is not null then
    if not exists (select 1 from salon_hostesses where id = v_h and jeweler_id = v) then raise exception 'Hostess non trovata'; end if;
  elsif nullif(btrim(coalesce(s ->> 'hostess_name', '')), '') is not null then
    insert into salon_hostesses (jeweler_id, name, email) values (v, btrim(s ->> 'hostess_name'), nullif(lower(btrim(coalesce(s ->> 'hostess_email', ''))), ''))
    on conflict (jeweler_id, lower(email)) where email is not null do update set name = excluded.name
    returning id into v_h;
  end if;
  if v_id is null then
    if not v_decl and not v_draft then raise exception 'Serve la dichiarazione del seller'; end if;
    insert into salons (jeweler_id, name, description, starts_at, tz, lang, currency, max_guests, catalog_until, hostess_id, invite_until, status,
      gift_kind, gift_percent, gift_fixed_cents, gift_min_cents, gift_max_cents, gift_excluded, gift_expires_at, followup, declared_at, declaration_version)
    values (v, btrim(s ->> 'name'), nullif(s ->> 'description', ''), v_start, coalesce(nullif(s ->> 'tz', ''), 'Europe/Rome'), coalesce(nullif(s ->> 'lang', ''), 'en'),
      coalesce(nullif(s ->> 'currency', ''), 'EUR'), nullif(s ->> 'max_guests', '')::int, v_until, v_h, v_start + interval '1 day',
      case when v_decl then 'scheduled' else 'draft' end,
      coalesce(nullif(s ->> 'gift_kind', ''), 'percent'), nullif(s ->> 'gift_percent', '')::numeric, nullif(s ->> 'gift_fixed_cents', '')::bigint,
      nullif(s ->> 'gift_min_cents', '')::bigint, nullif(s ->> 'gift_max_cents', '')::bigint,
      coalesce((select array_agg(x::uuid) from jsonb_array_elements_text(coalesce(s -> 'gift_excluded', '[]')) x), '{}'),
      nullif(s ->> 'gift_expires_at', '')::timestamptz, coalesce((s ->> 'followup')::boolean, true),
      case when v_decl then now() end, case when v_decl then coalesce(nullif(s ->> 'declaration_version', ''), '0.1-bozza-2026-11-28') end)
    returning id into v_id;
    insert into salon_audit (salon_id, jeweler_id, actor, action, detail) values (v_id, v, 'seller', 'created', jsonb_build_object('draft', not v_decl, 'declaration', s ->> 'declaration_version'));
  else
    select * into v_old from salons where id = v_id and jeweler_id = v for update;
    if v_old.id is null then raise exception 'Salon non trovato'; end if;
    update salons set name = btrim(s ->> 'name'), description = nullif(s ->> 'description', ''), starts_at = v_start, tz = coalesce(nullif(s ->> 'tz', ''), tz),
      lang = coalesce(nullif(s ->> 'lang', ''), lang), currency = coalesce(nullif(s ->> 'currency', ''), currency), max_guests = nullif(s ->> 'max_guests', '')::int,
      catalog_until = v_until, hostess_id = v_h, invite_until = greatest(invite_until, v_start + interval '1 day'),
      host_accepted_at = case when hostess_id is distinct from v_h then null else host_accepted_at end,
      gift_kind = coalesce(nullif(s ->> 'gift_kind', ''), gift_kind), gift_percent = nullif(s ->> 'gift_percent', '')::numeric,
      gift_fixed_cents = nullif(s ->> 'gift_fixed_cents', '')::bigint, gift_min_cents = nullif(s ->> 'gift_min_cents', '')::bigint,
      gift_max_cents = nullif(s ->> 'gift_max_cents', '')::bigint, gift_expires_at = nullif(s ->> 'gift_expires_at', '')::timestamptz,
      gift_excluded = coalesce((select array_agg(x::uuid) from jsonb_array_elements_text(coalesce(s -> 'gift_excluded', '[]')) x), '{}'),
      followup = coalesce((s ->> 'followup')::boolean, followup),
      -- una bozza diventa attiva quando il seller firma la dichiarazione
      status = case when status = 'draft' and v_decl then 'scheduled' else status end,
      declared_at = case when declared_at is null and v_decl then now() else declared_at end,
      declaration_version = case when declared_at is null and v_decl then coalesce(nullif(s ->> 'declaration_version', ''), '0.1-bozza-2026-11-28') else declaration_version end,
      updated_at = now()
     where id = v_id;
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
  -- l'attivazione richiede solo l'indispensabile: dichiarazione, hostess e almeno un pezzo
  select * into v_new from salons where id = v_id;
  if v_new.status = 'scheduled' and (v_new.hostess_id is null or not exists (select 1 from salon_items where salon_id = v_id)) then
    raise exception 'Per attivare il Salon servono la hostess e almeno un gioiello: salvalo come bozza' using errcode = '22023';
  end if;
  return v_id;
end $$;

create or replace function public.salon_set_status(p_token text, p_salon uuid, p_status text) returns boolean language plpgsql security definer set search_path = public as $$
declare v uuid := _salon_jeweler(p_token); s salons;
begin
  if p_status not in ('scheduled','done','cancelled') then raise exception 'Stato non valido'; end if;
  select * into s from salons where id = p_salon and jeweler_id = v for update;
  if s.id is null then return false; end if;
  if p_status = 'scheduled' and (s.declared_at is null or s.hostess_id is null or not exists (select 1 from salon_items where salon_id = p_salon)) then
    raise exception 'Per attivare il Salon servono la dichiarazione, la hostess e almeno un gioiello' using errcode = '22023';
  end if;
  update salons set status = p_status, updated_at = now(), gift_status = case when p_status = 'cancelled' then 'cancelled' else gift_status end where id = p_salon;
  insert into salon_audit (salon_id, jeweler_id, actor, action, detail) values (p_salon, v, 'seller', 'status', jsonb_build_object('status', p_status));
  return true;
end $$;

-- Duplica: configurazione, catalogo e regole del dono. Mai invitate, hostess, inviti o vendite (brief, 18).
create or replace function public.salon_duplicate(p_token text, p_salon uuid) returns uuid language plpgsql security definer set search_path = public as $$
declare v uuid := _salon_jeweler(p_token); s salons; v_id uuid; v_start timestamptz;
begin
  select * into s from salons where id = p_salon and jeweler_id = v;
  if s.id is null then raise exception 'Salon non trovato'; end if;
  v_start := case when s.starts_at > now() then s.starts_at + interval '7 days' else date_trunc('day', now()) + interval '14 days' + (s.starts_at - date_trunc('day', s.starts_at)) end;
  insert into salons (jeweler_id, name, description, starts_at, tz, lang, currency, max_guests, catalog_until, invite_until, status,
    gift_kind, gift_percent, gift_fixed_cents, gift_min_cents, gift_max_cents, gift_excluded, followup, followup_steps, duplicated_from)
  values (v, left(s.name || ' (copia)', 120), s.description, v_start, s.tz, s.lang, s.currency, s.max_guests, v_start + (s.catalog_until - s.starts_at), v_start + interval '1 day', 'draft',
    s.gift_kind, s.gift_percent, s.gift_fixed_cents, s.gift_min_cents, s.gift_max_cents, s.gift_excluded, s.followup, s.followup_steps, s.id)
  returning id into v_id;
  insert into salon_items (salon_id, piece_id, event_price_cents, position)
    select v_id, i.piece_id, i.event_price_cents, i.position from salon_items i join salon_pieces p on p.id = i.piece_id and p.active where i.salon_id = s.id;
  insert into salon_audit (salon_id, jeweler_id, actor, action, detail) values (v_id, v, 'seller', 'duplicated', jsonb_build_object('from', s.id));
  return v_id;
end $$;

create or replace function public.salon_list(p_token text) returns jsonb language plpgsql stable security definer set search_path = public as $$
declare v uuid := _salon_jeweler(p_token);
begin
  return jsonb_build_object(
    'salons', coalesce((select jsonb_agg(jsonb_build_object('id', s.id, 'name', s.name, 'starts_at', s.starts_at, 'tz', s.tz, 'status', s.status,
        'hostess', h.name, 'host_accepted', s.host_accepted_at is not null, 'declared', s.declared_at is not null,
        'invited', (select count(*) from salon_guests g where g.salon_id = s.id),
        'guests', (select count(*) from salon_guests g where g.salon_id = s.id and g.status = 'approved' and g.rsvp = 'yes'),
        'pending', (select count(*) from salon_guests g where g.salon_id = s.id and g.status = 'pending'),
        'items', (select count(*) from salon_items i where i.salon_id = s.id),
        'sales_cents', (select coalesce(sum(amount_cents - refunded_cents), 0) from salon_sales x where x.salon_id = s.id and x.status = 'registered' and x.currency = s.currency),
        'questions', (select count(*) from salon_questions q where q.salon_id = s.id and q.done_at is null),
        'messages', (select count(*) from salon_messages m where m.salon_id = s.id and m.done_at is null),
        'gift', _salon_gift(s.id), 'gift_kind', s.gift_kind, 'currency', s.currency, 'duplicated_from', s.duplicated_from) order by s.starts_at desc)
      from salons s left join salon_hostesses h on h.id = s.hostess_id where s.jeweler_id = v), '[]'::jsonb),
    'hostesses', coalesce((select jsonb_agg(jsonb_build_object('id', h.id, 'name', h.name, 'email', h.email, 'status', h.status,
        'salons', (select count(*) from salons s where s.hostess_id = h.id and s.status <> 'cancelled')) order by h.name)
      from salon_hostesses h where h.jeweler_id = v), '[]'::jsonb),
    'requests_new', (select count(*) from salon_requests r where r.jeweler_id = v and r.status = 'new'),
    'academy', coalesce((select jsonb_agg(module order by module) from salon_academy a where a.jeweler_id = v), '[]'::jsonb));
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
               'wishlist', case when g.share_wishlist then (select jsonb_agg(p.name order by w.created_at) from salon_wishlist w join salon_pieces p on p.id = w.piece_id where w.salon_id = s.id and w.user_id = g.user_id) end)
               order by g.created_at) from salon_guests g join auth.users u on u.id = g.user_id where g.salon_id = s.id), '[]'::jsonb),
    'guest_list', coalesce((select jsonb_agg(email order by email) from salon_guest_list where salon_id = s.id), '[]'::jsonb),
    'sales', coalesce((select jsonb_agg(jsonb_build_object('id', x.id, 'piece_id', x.piece_id, 'piece', p.name, 'order_ref', x.order_ref, 'amount_cents', x.amount_cents,
               'currency', x.currency, 'method', x.method, 'sold_at', x.sold_at, 'eligible', x.eligible, 'eligible_cents', x.eligible_cents, 'refunded_cents', x.refunded_cents,
               'note', x.note, 'status', x.status, 'guest_user_id', x.guest_user_id, 'guest', g.name,
               'after_event', x.sold_at > s.starts_at + interval '12 hours', 'source', x.source) order by x.sold_at desc)
               from salon_sales x left join salon_pieces p on p.id = x.piece_id left join salon_guests g on g.salon_id = x.salon_id and g.user_id = x.guest_user_id
               where x.salon_id = s.id), '[]'::jsonb),
    'questions', coalesce((select jsonb_agg(jsonb_build_object('id', q.id, 'body', q.body, 'piece', p.name, 'name', g.name, 'email', u.email, 'created_at', q.created_at, 'done', q.done_at is not null) order by q.created_at desc)
               from salon_questions q left join salon_pieces p on p.id = q.piece_id left join salon_guests g on g.salon_id = q.salon_id and g.user_id = q.user_id
               join auth.users u on u.id = q.user_id where q.salon_id = s.id), '[]'::jsonb),
    'messages', coalesce((select jsonb_agg(jsonb_build_object('id', m.id, 'body', m.body, 'created_at', m.created_at, 'done', m.done_at is not null) order by m.created_at desc)
               from salon_messages m where m.salon_id = s.id), '[]'::jsonb),
    'wish_total_cents', (select coalesce(sum(coalesce(i.event_price_cents, p.price_cents, 0)), 0) from salon_wishlist w join salon_items i on i.salon_id = w.salon_id and i.piece_id = w.piece_id
               join salon_pieces p on p.id = w.piece_id where w.salon_id = s.id),
    'gift', _salon_gift(s.id));
end $$;

-- ============================================================ vendite, rimborsi, annullamenti
create or replace function public.salon_sale_add(p_token text, p_salon uuid, x jsonb) returns uuid language plpgsql security definer set search_path = public as $$
declare v uuid := _salon_jeweler(p_token); s salons; v_id uuid; v_piece uuid := nullif(x ->> 'piece_id', '')::uuid; v_guest uuid := nullif(x ->> 'guest_user_id', '')::uuid;
begin
  select * into s from salons where id = p_salon and jeweler_id = v;
  if s.id is null then raise exception 'Salon non trovato'; end if;
  if v_piece is not null and not exists (select 1 from salon_pieces where id = v_piece and jeweler_id = v) then raise exception 'Pezzo non trovato'; end if;
  -- la cliente si associa solo se è un'invitata di questo Salon
  if v_guest is not null and not exists (select 1 from salon_guests where salon_id = p_salon and user_id = v_guest) then raise exception 'Cliente non trovata in questo Salon'; end if;
  insert into salon_sales (salon_id, piece_id, order_ref, amount_cents, currency, method, sold_at, eligible, eligible_cents, guest_user_id, note)
  values (p_salon, v_piece, btrim(x ->> 'order_ref'), (x ->> 'amount_cents')::bigint, coalesce(nullif(x ->> 'currency', ''), s.currency),
          coalesce(nullif(x ->> 'method', ''), 'pos'), coalesce(nullif(x ->> 'sold_at', '')::timestamptz, now()),
          coalesce((x ->> 'eligible')::boolean, true), nullif(x ->> 'eligible_cents', '')::bigint, v_guest, nullif(x ->> 'note', ''))
  returning id into v_id;
  insert into salon_audit (salon_id, jeweler_id, actor, action, detail) values (p_salon, v, 'seller', 'sale_add', jsonb_build_object('sale', v_id, 'amount', x ->> 'amount_cents'));
  return v_id;
exception when unique_violation then raise exception 'Vendita già registrata con questo numero d''ordine';
end $$;

-- rimborso parziale o totale, annullamento, importo ammissibile, cliente: il dono si ricalcola da solo
create or replace function public.salon_sale_edit(p_token text, p_sale uuid, x jsonb) returns boolean language plpgsql security definer set search_path = public as $$
declare v uuid := _salon_jeweler(p_token); r salon_sales; v_guest uuid := nullif(x ->> 'guest_user_id', '')::uuid;
begin
  select y.* into r from salon_sales y join salons s on s.id = y.salon_id where y.id = p_sale and s.jeweler_id = v for update;
  if r.id is null then return false; end if;
  if v_guest is not null and not exists (select 1 from salon_guests where salon_id = r.salon_id and user_id = v_guest) then raise exception 'Cliente non trovata in questo Salon'; end if;
  update salon_sales set
    refunded_cents = case when x ? 'refunded_cents' then coalesce(nullif(x ->> 'refunded_cents', '')::bigint, 0) else refunded_cents end,
    status = coalesce(nullif(x ->> 'status', ''), status),
    eligible = coalesce((x ->> 'eligible')::boolean, eligible),
    eligible_cents = case when x ? 'eligible_cents' then nullif(x ->> 'eligible_cents', '')::bigint else eligible_cents end,
    guest_user_id = case when x ? 'guest_user_id' then v_guest else guest_user_id end
   where id = p_sale;
  insert into salon_audit (salon_id, jeweler_id, actor, action, detail) values (r.salon_id, v, 'seller', 'sale_edit', jsonb_build_object('sale', p_sale) || x);
  return true;
end $$;

-- ============================================================ catalogo: disponibilità, collezioni, pezzi delle dirette
create or replace function public.salon_piece_available(p_token text, p_id uuid, p_available boolean) returns boolean language plpgsql security definer set search_path = public as $$
declare v uuid := _salon_jeweler(p_token);
begin
  update salon_pieces set available = coalesce(p_available, true), updated_at = now() where id = p_id and jeweler_id = v;
  return found;
end $$;

create or replace function public.salon_collections_list(p_token text) returns jsonb language plpgsql stable security definer set search_path = public as $$
declare v uuid := _salon_jeweler(p_token);
begin
  return coalesce((select jsonb_agg(jsonb_build_object('id', c.id, 'name', c.name,
      'pieces', coalesce((select jsonb_agg(i.piece_id order by i.position) from salon_collection_items i join salon_pieces p on p.id = i.piece_id and p.active where i.collection_id = c.id), '[]'::jsonb))
      order by c.created_at desc) from salon_collections c where c.jeweler_id = v), '[]'::jsonb);
end $$;

create or replace function public.salon_collection_save(p_token text, c jsonb) returns uuid language plpgsql security definer set search_path = public as $$
declare v uuid := _salon_jeweler(p_token); v_id uuid := nullif(c ->> 'id', '')::uuid; v_pos int := 0; x text;
begin
  if v_id is null then insert into salon_collections (jeweler_id, name) values (v, btrim(c ->> 'name')) returning id into v_id;
  else update salon_collections set name = btrim(c ->> 'name') where id = v_id and jeweler_id = v; if not found then raise exception 'Collezione non trovata'; end if;
  end if;
  delete from salon_collection_items where collection_id = v_id;
  for x in select jsonb_array_elements_text(coalesce(c -> 'pieces', '[]')) loop
    insert into salon_collection_items (collection_id, piece_id, position) select v_id, p.id, v_pos from salon_pieces p where p.id = x::uuid and p.jeweler_id = v and p.active on conflict do nothing;
    v_pos := v_pos + 1;
  end loop;
  return v_id;
end $$;

create or replace function public.salon_collection_delete(p_token text, p_id uuid) returns boolean language plpgsql security definer set search_path = public as $$
declare v uuid := _salon_jeweler(p_token);
begin
  delete from salon_collections where id = p_id and jeweler_id = v; return found;
end $$;

-- pezzi già su Uniqaia (dirette del seller): copia nome, prezzo, link e foto, una volta sola per pezzo
create or replace function public.salon_import_live(p_token text) returns integer language plpgsql security definer set search_path = public as $$
declare v uuid := _salon_jeweler(p_token); r record; v_n int := 0; v_id uuid; v_code text;
begin
  for r in select p.id, p.name, p.caption, p.price_cents, p.currency, p.buy_url, f.data photo from pieces p join shows s on s.id = p.show_id and s.jeweler_id = v
             left join piece_photos f on f.piece_id = p.id
            where coalesce(btrim(p.name), '') <> '' and not exists (select 1 from salon_pieces x where x.jeweler_id = v and x.source_piece_id = p.id) loop
    loop v_code := upper(substr(_hex(6), 1, 6)); exit when not exists (select 1 from salon_pieces where jeweler_id = v and code = v_code); end loop;
    insert into salon_pieces (jeweler_id, code, name, description, price_cents, currency, buy_url, source_piece_id)
    values (v, v_code, left(btrim(r.name), 120), nullif(left(btrim(coalesce(r.caption, '')), 2000), ''), r.price_cents, coalesce(nullif(r.currency, ''), 'EUR'),
            case when r.buy_url ~ '^https://[^\s]{4,}$' and length(r.buy_url) <= 500 then r.buy_url end, r.id)
    returning id into v_id;
    if r.photo ~ '^data:image/(jpeg|webp|png);base64,' and length(r.photo) < 700000 then insert into salon_piece_photos (piece_id, data) values (v_id, r.photo); end if;
    v_n := v_n + 1;
  end loop;
  return v_n;
end $$;

-- ============================================================ hostess (rubrica del seller)
create or replace function public.salon_hostess_save(p_token text, h jsonb) returns uuid language plpgsql security definer set search_path = public as $$
declare v uuid := _salon_jeweler(p_token); v_id uuid := nullif(h ->> 'id', '')::uuid;
begin
  if v_id is null then
    insert into salon_hostesses (jeweler_id, name, email, status) values (v, btrim(h ->> 'name'), nullif(lower(btrim(coalesce(h ->> 'email', ''))), ''), coalesce(nullif(h ->> 'status', ''), 'active'))
    returning id into v_id;
  else
    update salon_hostesses set name = btrim(h ->> 'name'), email = nullif(lower(btrim(coalesce(h ->> 'email', ''))), ''), status = coalesce(nullif(h ->> 'status', ''), status)
     where id = v_id and jeweler_id = v;
    if not found then raise exception 'Hostess non trovata'; end if;
  end if;
  return v_id;
exception when unique_violation then raise exception 'Hai già una hostess con questa email';
end $$;

create or replace function public.salon_hostesses_overview(p_token text) returns jsonb language plpgsql stable security definer set search_path = public as $$
declare v uuid := _salon_jeweler(p_token);
begin
  return coalesce((select jsonb_agg(jsonb_build_object('id', h.id, 'name', h.name, 'email', h.email, 'status', h.status,
      'events', (select count(*) from salons s where s.hostess_id = h.id and s.status in ('scheduled','done')),
      'last', (select max(s.starts_at) from salons s where s.hostess_id = h.id and s.status in ('scheduled','done')),
      'history', coalesce((select jsonb_agg(jsonb_build_object('id', s.id, 'name', s.name, 'starts_at', s.starts_at, 'status', s.status, 'currency', s.currency,
                 'sales_cents', (select coalesce(sum(x.amount_cents - x.refunded_cents), 0) from salon_sales x where x.salon_id = s.id and x.status = 'registered' and x.currency = s.currency),
                 'gift', _salon_gift(s.id)) order by s.starts_at desc) from salons s where s.hostess_id = h.id and s.status <> 'draft'), '[]'::jsonb),
      'requests', (select count(*) from salon_requests r join auth.users u on u.id = r.user_id where r.jeweler_id = v and h.email is not null and lower(u.email) = h.email))
      order by h.status, h.name) from salon_hostesses h where h.jeweler_id = v), '[]'::jsonb);
end $$;

-- ============================================================ My Clients (solo le invitate dei Salon di questo seller)
create or replace function public.salon_clients(p_token text) returns jsonb language plpgsql stable security definer set search_path = public as $$
declare v uuid := _salon_jeweler(p_token);
begin
  return coalesce((select jsonb_agg(c order by (c ->> 'last_at') desc) from (
    select jsonb_build_object('user_id', u.id, 'email', u.email,
      'name', (select g2.name from salon_guests g2 join salons s2 on s2.id = g2.salon_id where s2.jeweler_id = v and g2.user_id = u.id and g2.name is not null order by g2.created_at desc limit 1),
      'first_at', min(g.created_at), 'last_at', max(s.starts_at),
      'salons', count(*), 'attended', count(*) filter (where g.status = 'approved' and g.rsvp = 'yes'),
      'followup_ok', bool_or(g.followup_ok) filter (where g.created_at = (select max(g3.created_at) from salon_guests g3 join salons s3 on s3.id = g3.salon_id where s3.jeweler_id = v and g3.user_id = u.id)),
      'purchases', (select count(*) from salon_sales x join salons s4 on s4.id = x.salon_id where s4.jeweler_id = v and x.guest_user_id = u.id and x.status = 'registered'),
      'spent', (select jsonb_object_agg(cur, tot) from (select x.currency cur, sum(x.amount_cents - x.refunded_cents) tot from salon_sales x join salons s4 on s4.id = x.salon_id
                 where s4.jeweler_id = v and x.guest_user_id = u.id and x.status = 'registered' group by x.currency) z),
      -- wishlist solo dei Salon in cui la cliente ha scelto di condividerla
      'wishes', (select count(*) from salon_wishlist w join salon_guests g5 on g5.salon_id = w.salon_id and g5.user_id = w.user_id and g5.share_wishlist
                 join salons s5 on s5.id = w.salon_id where s5.jeweler_id = v and w.user_id = u.id),
      'questions', (select count(*) from salon_questions q join salons s6 on s6.id = q.salon_id where s6.jeweler_id = v and q.user_id = u.id and q.done_at is null),
      'requests', (select count(*) from salon_requests r where r.jeweler_id = v and r.user_id = u.id and r.status = 'new'),
      'hostess', exists (select 1 from salon_hostesses h where h.jeweler_id = v and h.email = lower(u.email))) c
    from salon_guests g join salons s on s.id = g.salon_id and s.jeweler_id = v join auth.users u on u.id = g.user_id
    group by u.id, u.email) t), '[]'::jsonb);
end $$;

-- ============================================================ Wishlist Manager (valore potenziale: non è fatturato)
create or replace function public.salon_wishlist_overview(p_token text) returns jsonb language plpgsql stable security definer set search_path = public as $$
declare v uuid := _salon_jeweler(p_token);
begin
  return jsonb_build_object(
    'pieces', coalesce((select jsonb_agg(z order by (z ->> 'saves')::int desc) from (
      select jsonb_build_object('id', p.id, 'code', p.code, 'name', p.name, 'available', p.available, 'active', p.active, 'currency', p.currency,
        'saves', count(*), 'salons', count(distinct w.salon_id),
        'value_cents', sum(coalesce(i.event_price_cents, p.price_cents, 0)),
        'bought', count(*) filter (where exists (select 1 from salon_sales x where x.salon_id = w.salon_id and x.piece_id = w.piece_id and x.guest_user_id = w.user_id and x.status = 'registered')),
        'questions', (select count(*) from salon_questions q where q.piece_id = p.id and q.done_at is null)) z
      from salon_wishlist w join salon_pieces p on p.id = w.piece_id and p.jeweler_id = v left join salon_items i on i.salon_id = w.salon_id and i.piece_id = w.piece_id
      group by p.id) t), '[]'::jsonb),
    'shared', coalesce((select jsonb_agg(jsonb_build_object('salon', s.name, 'salon_id', s.id, 'user_id', g.user_id, 'name', g.name, 'email', u.email, 'followup_ok', g.followup_ok,
        'pieces', (select jsonb_agg(jsonb_build_object('name', p.name, 'available', p.available,
                     'bought', exists (select 1 from salon_sales x where x.salon_id = s.id and x.piece_id = p.id and x.guest_user_id = g.user_id and x.status = 'registered'))
                     order by w.created_at) from salon_wishlist w join salon_pieces p on p.id = w.piece_id where w.salon_id = s.id and w.user_id = g.user_id))
        order by s.starts_at desc) from salon_guests g join salons s on s.id = g.salon_id and s.jeweler_id = v join auth.users u on u.id = g.user_id
        where g.share_wishlist and exists (select 1 from salon_wishlist w where w.salon_id = g.salon_id and w.user_id = g.user_id)), '[]'::jsonb),
    'private_count', (select count(*) from salon_wishlist w join salon_guests g on g.salon_id = w.salon_id and g.user_id = w.user_id and not g.share_wishlist
                       join salons s on s.id = w.salon_id where s.jeweler_id = v));
end $$;

-- ============================================================ Follow-up Manager
create or replace function public.salon_followup_overview(p_token text) returns jsonb language plpgsql stable security definer set search_path = public as $$
declare v uuid := _salon_jeweler(p_token);
begin
  return coalesce((select jsonb_agg(jsonb_build_object('id', s.id, 'name', s.name, 'starts_at', s.starts_at, 'tz', s.tz, 'status', s.status, 'followup', s.followup, 'steps', s.followup_steps,
      'recipients', (select count(*) from salon_guests g join viewer_profiles vp on vp.user_id = g.user_id and vp.reminders
                      where g.salon_id = s.id and g.status = 'approved' and g.rsvp = 'yes' and g.followup_ok),
      'no_consent', (select count(*) from salon_guests g where g.salon_id = s.id and g.status = 'approved' and g.rsvp = 'yes' and not g.followup_ok),
      'thanks_at', ((date_trunc('day', s.starts_at at time zone s.tz) + interval '1 day 9 hours') at time zone s.tz),
      'wishlist_at', s.starts_at + interval '24 hours',
      'log', coalesce((select jsonb_agg(jsonb_build_object('step', f.step, 'n', n, 'status', st)) from (
                 select f.step, coalesce(o.status, 'queued') st, count(*) n from salon_followups f left join outbox o on o.id = f.outbox_id
                  where f.salon_id = s.id group by f.step, coalesce(o.status, 'queued')) f), '[]'::jsonb),
      'wish_pieces', (select count(distinct w.piece_id) from salon_wishlist w where w.salon_id = s.id))
    order by s.starts_at desc) from salons s where s.jeweler_id = v and s.status in ('scheduled','done') and s.starts_at > now() - interval '60 days'), '[]'::jsonb);
end $$;

-- i passi dopo le 24 ore (48 ore, 7 e 30 giorni) restano spenti finché il Legal non li approva: comunicazioni commerciali
create or replace function public.salon_followup_set(p_token text, p_salon uuid, p_on boolean, p_steps jsonb) returns boolean language plpgsql security definer set search_path = public as $$
declare v uuid := _salon_jeweler(p_token);
begin
  update salons set followup = coalesce(p_on, followup),
    followup_steps = jsonb_build_object('thanks', coalesce((p_steps ->> 'thanks')::boolean, (followup_steps ->> 'thanks')::boolean, true),
                                        'wishlist', coalesce((p_steps ->> 'wishlist')::boolean, (followup_steps ->> 'wishlist')::boolean, true)),
    updated_at = now()
   where id = p_salon and jeweler_id = v;
  return found;
end $$;

create or replace function public.salon_followups_run() returns integer language plpgsql security definer set search_path = public as $$
declare r record; v_n int := 0; v_id bigint; v_base text := rtrim(coalesce(_cfg('SITE_BASE'), 'https://uniqaia.com'), '/'); v_items jsonb;
begin
  if not _salon_on() then return 0; end if;
  for r in
    select s.id sid, s.name, s.starts_at, s.tz, s.currency, s.host_show_name, s.followup_steps steps, h.name hostess, j.name seller, g.user_id, u.email, p.lang, p.unsub_token,
           ((date_trunc('day', s.starts_at at time zone s.tz) + interval '1 day 9 hours') at time zone s.tz) thanks_at
      from salons s join jewelers j on j.id = s.jeweler_id left join salon_hostesses h on h.id = s.hostess_id
      join salon_guests g on g.salon_id = s.id and g.status = 'approved' and g.rsvp = 'yes' and g.followup_ok
      join auth.users u on u.id = g.user_id and u.email_confirmed_at is not null and coalesce(u.email, '') <> ''
      join viewer_profiles p on p.user_id = g.user_id and p.reminders
     where s.followup and s.status in ('scheduled','done') and s.starts_at < now() and s.starts_at > now() - interval '10 days'
  loop
    if now() >= r.thanks_at and coalesce((r.steps ->> 'thanks')::boolean, true) then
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
    if now() >= r.starts_at + interval '24 hours' and coalesce((r.steps ->> 'wishlist')::boolean, true)
       and (exists (select 1 from salon_followups f where f.salon_id = r.sid and f.user_id = r.user_id and f.step = 'thanks') or not coalesce((r.steps ->> 'thanks')::boolean, true)) then
      -- solo pezzi ancora in catalogo e disponibili, non già venduti in questo Salon (brief fase 3, 24)
      select jsonb_agg(jsonb_build_object('name', p.name, 'price_cents', coalesce(i.event_price_cents, p.price_cents), 'currency', p.currency) order by w.created_at) into v_items
        from salon_wishlist w join salon_items i on i.salon_id = w.salon_id and i.piece_id = w.piece_id join salon_pieces p on p.id = w.piece_id and p.active and p.available
       where w.salon_id = r.sid and w.user_id = r.user_id
         and not exists (select 1 from salon_sales x where x.salon_id = r.sid and x.piece_id = w.piece_id and x.status = 'registered' and x.refunded_cents < x.amount_cents);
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

-- ============================================================ Hostess Gift Manager
create or replace function public.salon_gifts_overview(p_token text) returns jsonb language plpgsql stable security definer set search_path = public as $$
declare v uuid := _salon_jeweler(p_token);
begin
  return coalesce((select jsonb_agg(jsonb_build_object('id', s.id, 'name', s.name, 'starts_at', s.starts_at, 'status', s.status, 'hostess', h.name,
      'gift_kind', s.gift_kind, 'gift_percent', s.gift_percent, 'gift_fixed_cents', s.gift_fixed_cents, 'gift_min_cents', s.gift_min_cents, 'gift_max_cents', s.gift_max_cents,
      'excluded', cardinality(s.gift_excluded), 'note', s.gift_note, 'host_accepted', s.host_accepted_at is not null, 'gift', _salon_gift(s.id))
    order by s.starts_at desc) from salons s left join salon_hostesses h on h.id = s.hostess_id where s.jeweler_id = v and s.status <> 'draft'), '[]'::jsonb);
end $$;

create or replace function public.salon_gift_update(p_token text, p_salon uuid, x jsonb) returns boolean language plpgsql security definer set search_path = public as $$
declare v uuid := _salon_jeweler(p_token);
begin
  if coalesce(x ->> 'status', 'pending') not in ('pending','to_verify','confirmed','available','redeemed','cancelled','expired') then raise exception 'Stato non valido'; end if;
  update salons set gift_status = coalesce(nullif(x ->> 'status', ''), gift_status),
    gift_final_cents = case when x ? 'final_cents' then nullif(x ->> 'final_cents', '')::bigint else gift_final_cents end,
    gift_note = case when x ? 'note' then nullif(btrim(coalesce(x ->> 'note', '')), '') else gift_note end,
    gift_expires_at = case when x ? 'expires_at' then nullif(x ->> 'expires_at', '')::timestamptz else gift_expires_at end, updated_at = now()
   where id = p_salon and jeweler_id = v;
  if found then insert into salon_audit (salon_id, jeweler_id, actor, action, detail) values (p_salon, v, 'seller', 'gift', x); end if;
  return found;
end $$;

-- ============================================================ statistiche (solo dati veri del seller; vendite registrate a mano, divise per valuta)
create or replace function public.salon_stats(p_token text, p_from timestamptz, p_to timestamptz, p_hostess uuid default null, p_salon uuid default null) returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare v uuid := _salon_jeweler(p_token);
begin
  return (with ev as (
      select s.* from salons s where s.jeweler_id = v and s.status in ('scheduled','done') and s.starts_at >= p_from and s.starts_at < p_to
        and (p_hostess is null or s.hostess_id = p_hostess) and (p_salon is null or s.id = p_salon)),
    gs as (select g.* from salon_guests g join ev on ev.id = g.salon_id),
    sa as (select x.*, ev.starts_at ev_at from salon_sales x join ev on ev.id = x.salon_id where x.status = 'registered'),
    firsts as (select g.user_id, min(g.created_at) first_at from salon_guests g join salons s on s.id = g.salon_id where s.jeweler_id = v group by g.user_id)
  select jsonb_build_object(
    'events', (select count(*) from ev),
    'done', (select count(*) from ev where status = 'done' or starts_at < now()),
    'invited', (select count(*) from gs),
    'participants', (select count(*) from gs where status = 'approved' and rsvp = 'yes'),
    'new_clients', (select count(*) from firsts f where f.first_at >= p_from and f.first_at < p_to and exists (select 1 from gs where gs.user_id = f.user_id)),
    'buyers', (select count(distinct guest_user_id) from sa where guest_user_id is not null),
    'sales', (select count(*) from sa),
    'sales_linked', (select count(*) from sa where guest_user_id is not null),
    'net', coalesce((select jsonb_object_agg(currency, t) from (select currency, sum(amount_cents - refunded_cents) t from sa group by currency) z), '{}'::jsonb),
    'during', coalesce((select jsonb_object_agg(currency, t) from (select currency, sum(amount_cents - refunded_cents) t from sa where sold_at <= ev_at + interval '12 hours' group by currency) z), '{}'::jsonb),
    'after', coalesce((select jsonb_object_agg(currency, t) from (select currency, sum(amount_cents - refunded_cents) t from sa where sold_at > ev_at + interval '12 hours' group by currency) z), '{}'::jsonb),
    'refunds', coalesce((select jsonb_object_agg(currency, t) from (select currency, sum(refunded_cents) t from sa where refunded_cents > 0 group by currency) z), '{}'::jsonb),
    'verified', 0,
    'wishes', (select count(*) from salon_wishlist w join ev on ev.id = w.salon_id),
    'wishes_converted', (select count(*) from salon_wishlist w join ev on ev.id = w.salon_id
                          where exists (select 1 from sa where sa.salon_id = w.salon_id and sa.piece_id = w.piece_id and sa.guest_user_id = w.user_id)),
    'wishes_open', (select count(*) from salon_wishlist w join ev on ev.id = w.salon_id
                     where not exists (select 1 from sa where sa.salon_id = w.salon_id and sa.piece_id = w.piece_id and sa.guest_user_id = w.user_id)),
    'gifts', coalesce((select jsonb_object_agg(cur, t) from (select ev.currency cur, sum((_salon_gift(ev.id) ->> 'gift_cents')::bigint) t from ev group by ev.currency) z), '{}'::jsonb),
    'requests', (select count(*) from salon_requests r where r.jeweler_id = v and r.created_at >= p_from and r.created_at < p_to),
    'by_event', coalesce((select jsonb_agg(jsonb_build_object('id', ev.id, 'name', ev.name, 'starts_at', ev.starts_at, 'currency', ev.currency,
        'participants', (select count(*) from gs where gs.salon_id = ev.id and status = 'approved' and rsvp = 'yes'),
        'net', (select coalesce(sum(amount_cents - refunded_cents), 0) from sa where sa.salon_id = ev.id and sa.currency = ev.currency),
        'sales', (select count(*) from sa where sa.salon_id = ev.id)) order by ev.starts_at) from ev), '[]'::jsonb)));
end $$;

-- ============================================================ richieste di nuovi Salon (dalla cliente al gioielliere che già conosce)
create or replace function public.salon_request_new(p_salon uuid, p_note text) returns bigint language plpgsql security definer set search_path = public as $$
declare v_uid uuid := auth.uid(); v_j uuid; v_id bigint;
begin
  if not _salon_on() then raise exception 'salon off'; end if;
  if v_uid is null then raise exception 'login required' using errcode = '28000'; end if;
  select s.jeweler_id into v_j from salons s join salon_guests g on g.salon_id = s.id and g.user_id = v_uid and g.status = 'approved' where s.id = p_salon;
  if v_j is null then raise exception 'no access'; end if;
  if exists (select 1 from salon_requests where jeweler_id = v_j and user_id = v_uid and status = 'new') then raise exception 'already requested'; end if;
  insert into salon_requests (jeweler_id, user_id, from_salon_id, note) values (v_j, v_uid, p_salon, nullif(btrim(coalesce(p_note, '')), '')) returning id into v_id;
  return v_id;
end $$;

create or replace function public.salon_requests_list(p_token text) returns jsonb language plpgsql stable security definer set search_path = public as $$
declare v uuid := _salon_jeweler(p_token);
begin
  return coalesce((select jsonb_agg(jsonb_build_object('id', r.id, 'status', r.status, 'note', r.note, 'created_at', r.created_at, 'salon', s.name, 'email', u.email,
      'name', (select g.name from salon_guests g where g.salon_id = r.from_salon_id and g.user_id = r.user_id)) order by r.created_at desc)
    from salon_requests r join auth.users u on u.id = r.user_id left join salons s on s.id = r.from_salon_id where r.jeweler_id = v), '[]'::jsonb);
end $$;

create or replace function public.salon_request_decide(p_token text, p_id bigint, p_status text) returns boolean language plpgsql security definer set search_path = public as $$
declare v uuid := _salon_jeweler(p_token);
begin
  if p_status not in ('accepted','declined') then raise exception 'Stato non valido'; end if;
  update salon_requests set status = p_status, decided_at = now() where id = p_id and jeweler_id = v; return found;
end $$;

-- ============================================================ Academy, messaggi della hostess, servizi gemmologici
create or replace function public.salon_academy_set(p_token text, p_module text, p_done boolean) returns boolean language plpgsql security definer set search_path = public as $$
declare v uuid := _salon_jeweler(p_token);
begin
  if p_done then insert into salon_academy (jeweler_id, module) values (v, p_module) on conflict do nothing;
  else delete from salon_academy where jeweler_id = v and module = p_module; end if;
  return true;
end $$;

create or replace function public.salon_message_done(p_token text, p_id bigint) returns boolean language plpgsql security definer set search_path = public as $$
declare v uuid := _salon_jeweler(p_token);
begin
  update salon_messages m set done_at = coalesce(m.done_at, now()) from salons s where m.id = p_id and s.id = m.salon_id and s.jeweler_id = v; return found;
end $$;

create or replace function public.gem_request_new(p_token text, x jsonb) returns bigint language plpgsql security definer set search_path = public as $$
declare v uuid := _salon_jeweler(p_token); j jewelers; v_id bigint; v_s uuid := nullif(x ->> 'salon_id', '')::uuid;
begin
  if v_s is not null and not exists (select 1 from salons where id = v_s and jeweler_id = v) then v_s := null; end if;
  if (select count(*) from gem_requests where jeweler_id = v and created_at > now() - interval '1 day') >= 5 then raise exception 'Troppe richieste oggi'; end if;
  insert into gem_requests (jeweler_id, kind, salon_id, message, wanted) values (v, x ->> 'kind', v_s, btrim(x ->> 'message'), nullif(btrim(coalesce(x ->> 'wanted', '')), ''))
  returning id into v_id;
  select * into j from jewelers where id = v;
  -- l'amministrazione la riceve per email (casella seller@) e la gestisce dal pannello della gemmologa
  insert into outbox (template, lang, to_email, data) values ('gem_request', 'it', coalesce(_cfg('ADMIN_EMAIL'), 'seller@uniqaia.com'),
    jsonb_build_object('seller', j.name, 'email', j.contact_email, 'kind', x ->> 'kind', 'message', btrim(x ->> 'message'), 'wanted', x ->> 'wanted', 'id', v_id));
  perform _poke_mailer();
  return v_id;
end $$;

create or replace function public.gem_requests_mine(p_token text) returns jsonb language plpgsql stable security definer set search_path = public as $$
declare v uuid := _salon_jeweler(p_token);
begin
  return coalesce((select jsonb_agg(jsonb_build_object('id', r.id, 'kind', r.kind, 'message', r.message, 'wanted', r.wanted, 'status', r.status, 'created_at', r.created_at) order by r.created_at desc)
    from gem_requests r where r.jeweler_id = v), '[]'::jsonb);
end $$;

-- amministrazione: solo con il token della gemmologa (pannello, sezione Amministrazione)
create or replace function public.gem_requests_admin(p_token text, p_id bigint default null, p_status text default null) returns jsonb language plpgsql security definer set search_path = public as $$
begin
  if not exists (select 1 from staff_tokens where token = p_token and role = 'gemologist') then raise exception 'Token non valido'; end if;
  if p_id is not null and p_status in ('new','in_progress','closed') then update gem_requests set status = p_status, updated_at = now() where id = p_id; end if;
  return coalesce((select jsonb_agg(jsonb_build_object('id', r.id, 'seller', j.name, 'email', j.contact_email, 'kind', r.kind, 'message', r.message, 'wanted', r.wanted, 'status', r.status,
      'created_at', r.created_at, 'salon', s.name) order by r.status = 'closed', r.created_at desc)
    from gem_requests r join jewelers j on j.id = r.jeweler_id left join salons s on s.id = r.salon_id), '[]'::jsonb);
end $$;

-- ============================================================ Hostess Lounge
create or replace function public.host_view(p_token text) returns jsonb language plpgsql stable security definer set search_path = public as $$
declare s salons; h salon_hostesses; j jewelers; v_after boolean; v_base text := rtrim(coalesce(_cfg('SITE_BASE'), 'https://uniqaia.com'), '/');
begin
  if not _salon_on() then raise exception 'salon off'; end if;
  select * into s from salons where host_token = p_token and length(p_token) = 48 and status <> 'draft';
  if s.id is null then return null; end if;
  select * into h from salon_hostesses where id = s.hostess_id;
  select * into j from jewelers where id = s.jeweler_id;
  -- i totali solo dopo l'evento, così non si capisce chi ha comprato cosa durante la serata
  v_after := s.status = 'done' or now() > s.starts_at + interval '12 hours';
  return jsonb_build_object('name', s.name, 'description', s.description, 'starts_at', s.starts_at, 'tz', s.tz, 'lang', s.lang, 'status', s.status,
    'seller', j.name, 'seller_site', coalesce(j.shop_url, j.website), 'hostess', h.name, 'accepted', s.host_accepted_at is not null, 'show_name', s.host_show_name,
    'gift_kind', s.gift_kind, 'gift_percent', s.gift_percent, 'gift_fixed_cents', s.gift_fixed_cents, 'gift_min_cents', s.gift_min_cents,
    'gift_max_cents', s.gift_max_cents, 'currency', s.currency, 'excluded', cardinality(s.gift_excluded),
    'invite_url', case when s.host_accepted_at is not null and s.status = 'scheduled' then v_base || '/salon/?i=' || s.invite_token end,
    'invite_until', s.invite_until, 'items', (select count(*) from salon_items i where i.salon_id = s.id),
    'confirmed', (select count(*) from salon_guests g where g.salon_id = s.id and g.status = 'approved' and g.rsvp = 'yes'),
    'max_guests', s.max_guests,
    'pending', case when s.host_accepted_at is not null then coalesce((select jsonb_agg(jsonb_build_object('user_id', g.user_id, 'name', g.name) order by g.created_at)
                 from salon_guests g where g.salon_id = s.id and g.status = 'pending'), '[]'::jsonb) else '[]'::jsonb end,
    'gift', case when v_after then (_salon_gift(s.id) - 'eligible_cents') || jsonb_build_object('note', s.gift_note) else jsonb_build_object('status', s.gift_status) end,
    'after', v_after);
end $$;

-- la foto del primo gioiello della collezione, per la pagina della hostess
create or replace function public.host_photo(p_token text) returns text language plpgsql stable security definer set search_path = public as $$
begin
  if not _salon_on() then return null; end if;
  return (select f.data from salons s join salon_items i on i.salon_id = s.id join salon_piece_photos f on f.piece_id = i.piece_id
           where s.host_token = p_token and length(p_token) = 48 and s.status <> 'draft' order by i.position limit 1);
end $$;

create or replace function public.host_message(p_token text, p_body text) returns boolean language plpgsql security definer set search_path = public as $$
declare s salons;
begin
  if not _salon_on() then raise exception 'salon off'; end if;
  select * into s from salons where host_token = p_token and length(p_token) = 48 and status in ('scheduled','done');
  if s.id is null then raise exception 'Link non valido'; end if;
  if (select count(*) from salon_messages where salon_id = s.id and created_at > now() - interval '1 hour') >= 5 then raise exception 'too many'; end if;
  insert into salon_messages (salon_id, body) values (s.id, btrim(p_body));
  return true;
end $$;

-- ============================================================ My Jewelry Salon
create or replace function public.salon_my() returns jsonb language plpgsql stable security definer set search_path = public as $$
declare v_uid uuid := auth.uid(); v_email text;
begin
  if v_uid is null then raise exception 'login required' using errcode = '28000'; end if;
  if not _salon_on() then return jsonb_build_object('salons', '[]'::jsonb); end if;
  select lower(email) into v_email from auth.users where id = v_uid;
  return jsonb_build_object(
    'salons', salon_mine(),
    -- i gioielli salvati, con la disponibilità aggiornata; si aprono solo se la collezione è ancora aperta
    'wishlist', coalesce((select jsonb_agg(jsonb_build_object('salon_id', s.id, 'salon', s.name, 'seller', j.name, 'piece_id', p.id, 'code', p.code, 'name', p.name,
        'price_cents', coalesce(i.event_price_cents, p.price_cents), 'currency', p.currency, 'available', p.available and p.active,
        'open', _salon_guest_ok(s.id)) order by w.created_at desc)
      from salon_wishlist w join salons s on s.id = w.salon_id join jewelers j on j.id = s.jeweler_id join salon_pieces p on p.id = w.piece_id
      left join salon_items i on i.salon_id = w.salon_id and i.piece_id = w.piece_id where w.user_id = v_uid), '[]'::jsonb),
    'requests', coalesce((select jsonb_agg(jsonb_build_object('id', r.id, 'seller', j.name, 'status', r.status, 'created_at', r.created_at) order by r.created_at desc)
      from salon_requests r join jewelers j on j.id = r.jeweler_id where r.user_id = v_uid), '[]'::jsonb),
    -- ordini registrati dal gioielliere a nome della cliente (Uniqaia non incassa)
    'orders', coalesce((select jsonb_agg(jsonb_build_object('seller', j.name, 'piece', p.name, 'amount_cents', x.amount_cents - x.refunded_cents, 'currency', x.currency,
        'sold_at', x.sold_at, 'refunded', x.refunded_cents > 0) order by x.sold_at desc)
      from salon_sales x join salons s on s.id = x.salon_id join jewelers j on j.id = s.jeweler_id left join salon_pieces p on p.id = x.piece_id
      where x.guest_user_id = v_uid and x.status = 'registered'), '[]'::jsonb),
    -- se è anche hostess: il dono, solo dopo l'evento, mai le vendite
    'gifts', coalesce((select jsonb_agg(jsonb_build_object('salon', s.name, 'seller', j.name, 'starts_at', s.starts_at,
        'gift', case when s.status = 'done' or now() > s.starts_at + interval '12 hours' then _salon_gift(s.id) - 'eligible_cents' else jsonb_build_object('status', s.gift_status) end)
        order by s.starts_at desc)
      from salons s join salon_hostesses h on h.id = s.hostess_id and h.email = v_email join jewelers j on j.id = s.jeweler_id
      where s.status in ('scheduled','done') and s.host_accepted_at is not null), '[]'::jsonb));
end $$;

-- ============================================================ permessi
revoke all on function public.salon_duplicate(text, uuid), public.salon_sale_edit(text, uuid, jsonb), public.salon_piece_available(text, uuid, boolean),
  public.salon_collections_list(text), public.salon_collection_save(text, jsonb), public.salon_collection_delete(text, uuid), public.salon_import_live(text),
  public.salon_hostess_save(text, jsonb), public.salon_hostesses_overview(text), public.salon_clients(text), public.salon_wishlist_overview(text),
  public.salon_followup_overview(text), public.salon_followup_set(text, uuid, boolean, jsonb), public.salon_gifts_overview(text), public.salon_gift_update(text, uuid, jsonb),
  public.salon_stats(text, timestamptz, timestamptz, uuid, uuid), public.salon_requests_list(text), public.salon_request_decide(text, bigint, text),
  public.salon_academy_set(text, text, boolean), public.salon_message_done(text, bigint), public.gem_request_new(text, jsonb), public.gem_requests_mine(text),
  public.gem_requests_admin(text, bigint, text), public.host_photo(text), public.host_message(text, text), public.salon_request_new(uuid, text), public.salon_my() from public;
grant execute on function public.salon_duplicate(text, uuid), public.salon_sale_edit(text, uuid, jsonb), public.salon_piece_available(text, uuid, boolean),
  public.salon_collections_list(text), public.salon_collection_save(text, jsonb), public.salon_collection_delete(text, uuid), public.salon_import_live(text),
  public.salon_hostess_save(text, jsonb), public.salon_hostesses_overview(text), public.salon_clients(text), public.salon_wishlist_overview(text),
  public.salon_followup_overview(text), public.salon_followup_set(text, uuid, boolean, jsonb), public.salon_gifts_overview(text), public.salon_gift_update(text, uuid, jsonb),
  public.salon_stats(text, timestamptz, timestamptz, uuid, uuid), public.salon_requests_list(text), public.salon_request_decide(text, bigint, text),
  public.salon_academy_set(text, text, boolean), public.salon_message_done(text, bigint), public.gem_request_new(text, jsonb), public.gem_requests_mine(text),
  public.gem_requests_admin(text, bigint, text), public.host_photo(text), public.host_message(text, text) to anon, authenticated;
grant execute on function public.salon_request_new(uuid, text), public.salon_my() to authenticated;
