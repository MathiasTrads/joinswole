-- =====================================================================
-- Julefrokost-dysten · Supabase-opsætning
-- Kør hele filen i Supabase → SQL Editor → New query → Run.
-- Filen kan køres igen uden at gå i stykker (idempotent), men
-- seed-delen nederst lægger kun retter ind, hvis tabellen er tom.
-- =====================================================================

-- ---------- 1. Tabeller ----------------------------------------------

-- Retterne. Offentlig læsbar. "taken" er det eneste, deltagerne ser.
create table if not exists public.jf_dishes (
  id          bigint generated always as identity primary key,
  category    text   not null,
  name        text   not null unique,
  description text,
  sort        int    not null default 0,
  taken       boolean not null default false
);

-- Hvem har valgt hvad. ALDRIG læsbar for deltagerne (ingen RLS-policy).
create table if not exists public.jf_claims (
  dish_id     bigint primary key references public.jf_dishes(id) on delete cascade,
  participant text   not null,
  token       uuid   not null unique,          -- én ret pr. browser
  claimed_at  timestamptz not null default now()
);
create unique index if not exists jf_claims_participant_uq
  on public.jf_claims (lower(trim(participant)));   -- én ret pr. navn

-- Indstillinger: hvornår listen åbner + arrangørens hemmelige nøgle.
create table if not exists public.jf_settings (
  id        int primary key default 1 check (id = 1),
  opens_at  timestamptz not null,
  admin_key text not null default replace(gen_random_uuid()::text, '-', '')
);

insert into public.jf_settings (id, opens_at)
values (1, '2026-12-04 12:00:00+01')
on conflict (id) do nothing;

-- ---------- 2. Sikkerhed (RLS) ---------------------------------------

alter table public.jf_dishes   enable row level security;
alter table public.jf_claims   enable row level security;
alter table public.jf_settings enable row level security;

-- Deltagere må kun LÆSE retterne (navn + taget ja/nej). Intet andet.
drop policy if exists "jf_dishes_read" on public.jf_dishes;
create policy "jf_dishes_read" on public.jf_dishes
  for select to anon, authenticated using (true);

-- jf_claims og jf_settings har bevidst INGEN policies → ingen direkte adgang.
revoke all on public.jf_claims, public.jf_settings from anon, authenticated;
revoke insert, update, delete on public.jf_dishes from anon, authenticated;
grant select on public.jf_dishes to anon, authenticated;

-- ---------- 3. Funktioner (det eneste deltagerne kan kalde) ----------

-- Tidspunkt for åbning + serverens ur (så nedtællingen ikke kan snydes).
create or replace function public.jf_status()
returns json
language sql stable security definer set search_path = public
as $$
  select json_build_object('opens_at', opens_at, 'now', now())
  from jf_settings where id = 1;
$$;

-- Vælg en ret. Atomisk: to der klikker samtidig → kun én vinder.
create or replace function public.jf_claim(p_dish_id bigint, p_name text, p_token uuid)
returns json
language plpgsql security definer set search_path = public
as $$
declare
  v_opens timestamptz;
  v_name  text := trim(coalesce(p_name, ''));
  v_dish  text;
begin
  select opens_at into v_opens from jf_settings where id = 1;
  if now() < v_opens then
    return json_build_object('ok', false, 'error', 'not_open');
  end if;
  if length(v_name) < 2 or length(v_name) > 40 then
    return json_build_object('ok', false, 'error', 'bad_name');
  end if;
  if exists (select 1 from jf_claims where token = p_token) then
    return json_build_object('ok', false, 'error', 'already_claimed');
  end if;
  if exists (select 1 from jf_claims where lower(participant) = lower(v_name)) then
    return json_build_object('ok', false, 'error', 'name_taken');
  end if;

  -- Lås retten: kun hvis den stadig er ledig.
  update jf_dishes set taken = true
   where id = p_dish_id and taken = false
  returning name into v_dish;

  if v_dish is null then
    return json_build_object('ok', false, 'error', 'dish_taken');
  end if;

  insert into jf_claims (dish_id, participant, token) values (p_dish_id, v_name, p_token);
  return json_build_object('ok', true, 'dish', v_dish);
exception when unique_violation then
  -- Kapløb på navn/token: blokkens ændringer rulles automatisk tilbage.
  return json_build_object('ok', false, 'error', 'already_claimed');
end;
$$;

-- "Hvad valgte jeg?" – kun med browserens egen hemmelige token.
create or replace function public.jf_my_claim(p_token uuid)
returns json
language sql stable security definer set search_path = public
as $$
  select json_build_object('dish', d.name, 'participant', c.participant)
  from jf_claims c join jf_dishes d on d.id = c.dish_id
  where c.token = p_token;
$$;

-- Arrangørens overblik – kræver admin-nøglen.
create or replace function public.jf_admin_overview(p_key text)
returns json
language plpgsql stable security definer set search_path = public
as $$
begin
  if not exists (select 1 from jf_settings where id = 1 and admin_key = p_key) then
    return json_build_object('ok', false);
  end if;
  return json_build_object(
    'ok', true,
    'opens_at', (select opens_at from jf_settings where id = 1),
    'claims', coalesce((
      select json_agg(json_build_object(
               'participant', c.participant, 'dish', d.name,
               'category', d.category, 'claimed_at', c.claimed_at)
             order by c.claimed_at)
      from jf_claims c join jf_dishes d on d.id = c.dish_id), '[]'::json));
end;
$$;

-- Arrangør: flyt åbningstidspunktet.
create or replace function public.jf_admin_set_open(p_key text, p_opens_at timestamptz)
returns json
language plpgsql security definer set search_path = public
as $$
begin
  update jf_settings set opens_at = p_opens_at where id = 1 and admin_key = p_key;
  return json_build_object('ok', found);
end;
$$;

-- Arrangør: frigiv en ret igen (fx hvis nogen har valgt forkert).
create or replace function public.jf_admin_release(p_key text, p_dish text)
returns json
language plpgsql security definer set search_path = public
as $$
declare v_id bigint;
begin
  if not exists (select 1 from jf_settings where id = 1 and admin_key = p_key) then
    return json_build_object('ok', false);
  end if;
  select id into v_id from jf_dishes where name = p_dish;
  delete from jf_claims where dish_id = v_id;
  update jf_dishes set taken = false where id = v_id;
  return json_build_object('ok', v_id is not null);
end;
$$;

revoke all on function public.jf_status()                              from public;
revoke all on function public.jf_claim(bigint, text, uuid)             from public;
revoke all on function public.jf_my_claim(uuid)                        from public;
revoke all on function public.jf_admin_overview(text)                  from public;
revoke all on function public.jf_admin_set_open(text, timestamptz)     from public;
revoke all on function public.jf_admin_release(text, text)             from public;
grant execute on function public.jf_status()                           to anon, authenticated;
grant execute on function public.jf_claim(bigint, text, uuid)          to anon, authenticated;
grant execute on function public.jf_my_claim(uuid)                     to anon, authenticated;
grant execute on function public.jf_admin_overview(text)               to anon, authenticated;
grant execute on function public.jf_admin_set_open(text, timestamptz)  to anon, authenticated;
grant execute on function public.jf_admin_release(text, text)          to anon, authenticated;

-- ---------- 4. Realtime: retter forsvinder live for alle ------------
do $$
begin
  if exists (select 1 from pg_publication where pubname = 'supabase_realtime')
     and not exists (select 1 from pg_publication_tables
                     where pubname = 'supabase_realtime' and tablename = 'jf_dishes') then
    execute 'alter publication supabase_realtime add table public.jf_dishes';
  end if;
end $$;

-- ---------- 5. Retterne ---------------------------------------------
insert into public.jf_dishes (category, name, description, sort)
select * from (values
  ('Sild','Marinerede sild','Klassisk med løg og rugbrød',10),
  ('Sild','Karrysild','Med æble, karrysalat og kapers',11),
  ('Sild','Kryddersild','Med rødløg og kapers',12),
  ('Sild','Sherrysild','Sød og fyldig',13),
  ('Sild','Stegte sild i eddike','Lune af dagen før',14),
  ('Sild','Hjemmelavet sildesalat','Med rødbeder og æble',15),
  ('Fisk','Æg og rejer','Med mayonnaise og dild',20),
  ('Fisk','Røget laks','Med rygeost eller røræg',21),
  ('Fisk','Gravad laks','Med rævesauce',22),
  ('Fisk','Stjerneskud','Rødspætte, rejer og asparges',23),
  ('Fisk','Fiskefrikadeller','Med remoulade',24),
  ('Fisk','Lun fiskefilet','Paneret, med citron og remoulade',25),
  ('Fisk','Tunmousse','Med rejer',26),
  ('Lune retter & kød','Flæskesteg','Med sprød svær',30),
  ('Lune retter & kød','Ribbensteg','Med rødkål',31),
  ('Lune retter & kød','Frikadeller','Lune, med rødkål',32),
  ('Lune retter & kød','Medisterpølse','Med sennep',33),
  ('Lune retter & kød','Hamburgerryg med grønlangkål','Med brunede kartofler',34),
  ('Lune retter & kød','Tarteletter','Med høns i asparges',35),
  ('Lune retter & kød','Lun leverpostej','Med bacon og champignon',36),
  ('Lune retter & kød','Mørbradbøf','Med bløde løg',37),
  ('Lune retter & kød','Andesteg','Med sky og svesker',38),
  ('Pålæg & kolde fade','Rullepølse','Med sky og rå løg',40),
  ('Pålæg & kolde fade','Sylte','Med sennep og rødbeder',41),
  ('Pålæg & kolde fade','Hamburgerryg (kold)','Med italiensk salat',42),
  ('Pålæg & kolde fade','Kalkunbryst','Med waldorfsalat',43),
  ('Pålæg & kolde fade','Hønsesalat','Med bacon og agurk',44),
  ('Tilbehør','Hjemmelavet rødkål','Med solbær og appelsin',50),
  ('Tilbehør','Brunede kartofler','Karamelliserede',51),
  ('Tilbehør','Waldorfsalat','Selleri, æble og valnødder',52),
  ('Tilbehør','Grønkålssalat','Med tranebær og mandler',53),
  ('Tilbehør','Hjemmebagt rugbrød','Det hele hviler på det',54),
  ('Ost','Gammel ost med fedt og sky','Med rom og rugbrød',60),
  ('Ost','Osteanretning','Med kompot og knækbrød',61),
  ('Dessert & søde sager','Risalamande','Med kirsebærsauce og mandelgave',70),
  ('Dessert & søde sager','Æbleskiver','Med syltetøj og flormelis',71),
  ('Dessert & søde sager','Klejner & småkager','Brunkager, vaniljekranse',72),
  ('Dessert & søde sager','Ris à la mande-trifli','Moderne twist',73),
  ('Dessert & søde sager','Juleæblekage','Med flødeskum og makroner',74)
) as v(category, name, description, sort)
where not exists (select 1 from public.jf_dishes);

-- ---------- 6. Din admin-nøgle --------------------------------------
-- Resultatet herunder er din hemmelige nøgle til admin-siden. Del den ikke.
select admin_key as "Din admin-nøgle (gem den)" from public.jf_settings where id = 1;
