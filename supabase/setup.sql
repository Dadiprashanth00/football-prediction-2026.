-- Football Prediction 2026: accounts + login record
-- Run once in Supabase: SQL Editor -> New query -> paste all -> Run.

create table if not exists public.profiles (
  id            uuid primary key references auth.users(id) on delete cascade,
  username      text not null unique check (username ~ '^[a-z0-9_]{3,20}$'),
  email         text,
  role          text not null default 'user' check (role in ('user','founder')),
  blocked       boolean not null default false,
  premium_until timestamptz,
  created_at    timestamptz not null default now(),
  last_seen     timestamptz,
  last_platform text,
  last_device   text,
  last_city     text
);

create table if not exists public.logins (
  id        bigint generated always as identity primary key,
  user_id   uuid not null references public.profiles(id) on delete cascade,
  username  text not null,
  kind      text not null check (kind in ('signup','login','open')),
  platform  text,
  device    text,
  browser   text,
  city      text,
  region    text,
  country   text,
  at        timestamptz not null default now()
);
create index if not exists logins_at_idx on public.logins (at desc);
create index if not exists logins_user_idx on public.logins (user_id, at desc);

alter table public.profiles enable row level security;
alter table public.logins   enable row level security;

create or replace function public.is_founder() returns boolean
language sql stable security definer set search_path = public as $$
  select exists (select 1 from public.profiles where id = auth.uid() and role = 'founder');
$$;

-- Read rules: everyone sees only their own row; the founder sees everything.
-- There are no insert/update/delete rules, so all writes go through the functions below.
drop policy if exists profiles_read on public.profiles;
create policy profiles_read on public.profiles for select using (id = auth.uid() or public.is_founder());
drop policy if exists logins_read on public.logins;
create policy logins_read on public.logins for select using (user_id = auth.uid() or public.is_founder());

-- A profile is created automatically for every new sign-up.
create or replace function public.handle_new_user() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  insert into public.profiles (id, username, email)
  values (new.id, lower(coalesce(new.raw_user_meta_data->>'username', split_part(new.email, '@', 1))), lower(new.email));
  return new;
end $$;
drop trigger if exists on_auth_user_created on auth.users;
create trigger on_auth_user_created after insert on auth.users
  for each row execute function public.handle_new_user();

-- Lets the sign-up screen say "that username is taken" before the account is created.
create or replace function public.username_taken(p_username text) returns boolean
language sql stable security definer set search_path = public as $$
  select exists (select 1 from public.profiles where username = lower(p_username));
$$;
revoke all on function public.username_taken(text) from public;
grant execute on function public.username_taken(text) to anon, authenticated;

-- Records a sign-up, sign-in or app open for the signed-in user. Returns 'ok' or 'blocked'.
create or replace function public.log_event(p_kind text, p_platform text, p_device text, p_browser text,
                                            p_city text, p_region text, p_country text) returns text
language plpgsql security definer set search_path = public as $$
declare me public.profiles;
begin
  select * into me from public.profiles where id = auth.uid();
  if me.id is null then raise exception 'not signed in'; end if;
  if me.blocked then return 'blocked'; end if;
  if p_kind not in ('signup','login','open') then raise exception 'bad kind'; end if;
  insert into public.logins (user_id, username, kind, platform, device, browser, city, region, country)
  values (me.id, me.username, p_kind, left(p_platform,20), left(p_device,60), left(p_browser,40),
          left(p_city,60), left(p_region,60), left(p_country,60));
  update public.profiles set last_seen = now(), last_platform = left(p_platform,20),
         last_device = left(p_device,60), last_city = left(p_city,60) where id = me.id;
  return 'ok';
end $$;

-- Founder dashboard numbers.
create or replace function public.admin_overview() returns json
language plpgsql stable security definer set search_path = public as $$
begin
  if not public.is_founder() then raise exception 'founder only'; end if;
  return json_build_object(
    'total_users',  (select count(*) from public.profiles),
    'signups_7d',   (select count(*) from public.profiles where created_at > now() - interval '7 days'),
    'active_today', (select count(*) from public.profiles where last_seen > date_trunc('day', now() at time zone 'Asia/Kolkata') at time zone 'Asia/Kolkata'),
    'active_7d',    (select count(*) from public.profiles where last_seen > now() - interval '7 days'),
    'app_users',    (select count(distinct user_id) from public.logins where platform = 'app'),
    'web_users',    (select count(distinct user_id) from public.logins where platform = 'web'),
    'opens_today',  (select count(*) from public.logins where at > date_trunc('day', now() at time zone 'Asia/Kolkata') at time zone 'Asia/Kolkata'),
    'blocked',      (select count(*) from public.profiles where blocked),
    'premium_users',(select count(*) from public.profiles where premium_until > now())
  );
end $$;

create or replace function public.admin_set_blocked(p_user uuid, p_blocked boolean) returns void
language plpgsql security definer set search_path = public as $$
begin
  if not public.is_founder() then raise exception 'founder only'; end if;
  if p_user = auth.uid() then raise exception 'you cannot block yourself'; end if;
  update public.profiles set blocked = p_blocked where id = p_user;
end $$;

-- Founder gives or removes Premium (p_until = null removes it).
create or replace function public.admin_set_premium(p_user uuid, p_until timestamptz) returns void
language plpgsql security definer set search_path = public as $$
begin
  if not public.is_founder() then raise exception 'founder only'; end if;
  update public.profiles set premium_until = p_until where id = p_user;
end $$;
revoke all on function public.admin_set_premium(uuid,timestamptz) from public, anon;
grant execute on function public.admin_set_premium(uuid,timestamptz) to authenticated;

revoke all on function public.log_event(text,text,text,text,text,text,text) from public, anon;
revoke all on function public.admin_overview() from public, anon;
revoke all on function public.admin_set_blocked(uuid,boolean) from public, anon;
grant execute on function public.log_event(text,text,text,text,text,text,text) to authenticated;
grant execute on function public.admin_overview() to authenticated;
grant execute on function public.admin_set_blocked(uuid,boolean) to authenticated;
grant select on public.profiles, public.logins to authenticated;

-- AFTER you have signed up in the app with your founder username, run this one line
-- (change the username) to make that account the founder:
-- update public.profiles set role = 'founder' where username = 'your_username';
