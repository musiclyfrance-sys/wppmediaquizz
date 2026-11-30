-- ╔════════════════════════════════════════════════════════════════════╗
-- ║  WPP Quiz — Comptes admin                                          ║
-- ║  À exécuter dans : Supabase → SQL Editor → New query (ré-exécutable)║
-- ╚════════════════════════════════════════════════════════════════════╝
-- Les mots de passe sont chiffrés (bcrypt) et les tables ne sont lisibles
-- par personne via l'API : tout passe par les fonctions wpp_admin_*.

create extension if not exists pgcrypto with schema extensions;

create table if not exists public.wpp_admins (
  email       text        primary key,
  pass_hash   text        not null,
  created_by  text,
  created_at  timestamptz not null default now()
);

create table if not exists public.wpp_admin_sessions (
  token       text        primary key,
  email       text        not null references public.wpp_admins(email) on delete cascade,
  expires_at  timestamptz not null
);

-- RLS sans aucune policy = aucun accès direct depuis le site.
alter table public.wpp_admins         enable row level security;
alter table public.wpp_admin_sessions enable row level security;
revoke all on public.wpp_admins, public.wpp_admin_sessions from anon, authenticated;

-- Premier admin. Le mot de passe initial était visible dans l'ancien code :
-- change-le dans Admin → Accès dès la première connexion.
insert into public.wpp_admins (email, pass_hash)
values ('yassir.sabounji@wppmedia.com', extensions.crypt('yassir123', extensions.gen_salt('bf', 10)))
on conflict (email) do nothing;

create or replace function public.wpp_admin_login(p_email text, p_pass text)
returns text language plpgsql security definer set search_path = public, extensions as $$
declare v_email text := lower(trim(coalesce(p_email, ''))); v_token text;
begin
  if not exists (select 1 from wpp_admins a where a.email = v_email and a.pass_hash = crypt(p_pass, a.pass_hash)) then
    return null;
  end if;
  delete from wpp_admin_sessions s where s.expires_at < now();
  v_token := encode(gen_random_bytes(32), 'hex');
  insert into wpp_admin_sessions (token, email, expires_at) values (v_token, v_email, now() + interval '12 hours');
  return v_token;
end $$;

create or replace function public.wpp_admin_require(p_token text)
returns text language plpgsql security definer set search_path = public as $$
declare v_email text;
begin
  select s.email into v_email from wpp_admin_sessions s where s.token = p_token and s.expires_at > now();
  if v_email is null then
    raise exception 'Session expirée, reconnecte-toi.' using errcode = '28000';
  end if;
  return v_email;
end $$;
revoke execute on function public.wpp_admin_require(text) from public, anon, authenticated;

create or replace function public.wpp_admin_logout(p_token text)
returns void language sql security definer set search_path = public as $$
  delete from wpp_admin_sessions where token = p_token;
$$;

create or replace function public.wpp_admin_list(p_token text)
returns table (email text, created_by text, created_at timestamptz)
language plpgsql security definer set search_path = public as $$
begin
  perform wpp_admin_require(p_token);
  return query select a.email, a.created_by, a.created_at from wpp_admins a order by a.created_at;
end $$;

create or replace function public.wpp_admin_add(p_token text, p_email text, p_pass text)
returns void language plpgsql security definer set search_path = public, extensions as $$
declare v_me text := wpp_admin_require(p_token); v_email text := lower(trim(coalesce(p_email, '')));
begin
  if v_email !~ '^[^@[:space:]]+@[^@[:space:]]+\.[^@[:space:]]+$' then raise exception 'Email invalide.'; end if;
  if length(coalesce(p_pass, '')) < 6 then raise exception 'Mot de passe trop court (6 caractères minimum).'; end if;
  if exists (select 1 from wpp_admins a where a.email = v_email) then raise exception 'Cet email a déjà un accès admin.'; end if;
  insert into wpp_admins (email, pass_hash, created_by) values (v_email, crypt(p_pass, gen_salt('bf', 10)), v_me);
end $$;

create or replace function public.wpp_admin_set_password(p_token text, p_email text, p_pass text)
returns void language plpgsql security definer set search_path = public, extensions as $$
declare v_email text := lower(trim(coalesce(p_email, '')));
begin
  perform wpp_admin_require(p_token);
  if length(coalesce(p_pass, '')) < 6 then raise exception 'Mot de passe trop court (6 caractères minimum).'; end if;
  update wpp_admins a set pass_hash = crypt(p_pass, gen_salt('bf', 10)) where a.email = v_email;
  if not found then raise exception 'Admin introuvable.'; end if;
  delete from wpp_admin_sessions s where s.email = v_email and s.token <> p_token;
end $$;

create or replace function public.wpp_admin_delete(p_token text, p_email text)
returns void language plpgsql security definer set search_path = public as $$
declare v_me text := wpp_admin_require(p_token); v_email text := lower(trim(coalesce(p_email, '')));
begin
  if v_email = v_me then raise exception 'Tu ne peux pas supprimer ton propre compte.'; end if;
  delete from wpp_admins a where a.email = v_email;
  if not found then raise exception 'Admin introuvable.'; end if;
end $$;

grant execute on function
  public.wpp_admin_login(text, text),
  public.wpp_admin_logout(text),
  public.wpp_admin_list(text),
  public.wpp_admin_add(text, text, text),
  public.wpp_admin_set_password(text, text, text),
  public.wpp_admin_delete(text, text)
to anon, authenticated;

notify pgrst, 'reload schema';
