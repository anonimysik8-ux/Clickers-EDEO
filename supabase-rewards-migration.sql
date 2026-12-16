create extension if not exists pgcrypto;

create table if not exists public.edeo_daily_claims (
  user_id uuid not null,
  claim_date date not null default current_date,
  claimed_at timestamptz not null default now(),
  primary key (user_id, claim_date)
);

create table if not exists public.edeo_reward_grants (
  id uuid primary key default gen_random_uuid(),
  title text not null,
  description text default '',
  coins bigint not null default 0 check (coins >= 0),
  created_by uuid not null,
  created_at timestamptz not null default now(),
  is_active boolean not null default true
);

create table if not exists public.edeo_reward_claims (
  id uuid primary key default gen_random_uuid(),
  grant_id uuid not null references public.edeo_reward_grants(id) on delete cascade,
  user_id uuid not null,
  claimed_at timestamptz not null default now(),
  unique(grant_id,user_id)
);

alter table public.edeo_daily_claims enable row level security;
alter table public.edeo_reward_grants enable row level security;
alter table public.edeo_reward_claims enable row level security;

drop policy if exists "edeo_daily_read" on public.edeo_daily_claims;
create policy "edeo_daily_read" on public.edeo_daily_claims
for select to authenticated using (user_id=auth.uid());

drop policy if exists "edeo_grants_owner_read" on public.edeo_reward_grants;
create policy "edeo_grants_owner_read" on public.edeo_reward_grants
for select to authenticated
using (exists(select 1 from public.profiles p where p.id=auth.uid() and p.role='owner'));

drop policy if exists "edeo_claims_own_read" on public.edeo_reward_claims;
create policy "edeo_claims_own_read" on public.edeo_reward_claims
for select to authenticated using (user_id=auth.uid());

create or replace function public.edeo_is_owner()
returns boolean
language sql stable security definer
set search_path=public
as $$
  select exists(
    select 1 from public.profiles
    where id=auth.uid() and role='owner'
  );
$$;

create or replace function public.edeo_claim_daily_reward()
returns jsonb
language plpgsql security definer
set search_path=public
as $$
begin
  if auth.uid() is null then
    return jsonb_build_object('success',false,'message','Нужно войти');
  end if;

  insert into public.edeo_daily_claims(user_id,claim_date)
  values(auth.uid(),current_date)
  on conflict do nothing;

  if not found then
    return jsonb_build_object('success',false,'message','Награда уже получена');
  end if;

  update public.game_stats
  set coins=coins+100
  where user_id=auth.uid();

  if not found then
    insert into public.game_stats(user_id,coins)
    values(auth.uid(),100);
  end if;

  return jsonb_build_object('success',true,'coins',100);
end;
$$;

create or replace function public.edeo_owner_grant_all(
  p_title text,
  p_description text,
  p_coins bigint
)
returns jsonb
language plpgsql security definer
set search_path=public
as $$
declare
  gid uuid;
  total integer;
begin
  if not public.edeo_is_owner() then
    raise exception 'Доступ запрещён';
  end if;

  if coalesce(trim(p_title),'')='' or p_coins<0 then
    raise exception 'Проверь название и количество монет';
  end if;

  insert into public.edeo_reward_grants(title,description,coins,created_by)
  values(p_title,p_description,p_coins,auth.uid())
  returning id into gid;

  insert into public.edeo_reward_claims(grant_id,user_id)
  select gid,id from public.profiles
  on conflict do nothing;

  get diagnostics total = row_count;

  return jsonb_build_object('success',true,'grant_id',gid,'players',total);
end;
$$;

create or replace function public.edeo_claim_owner_reward(p_grant_id uuid)
returns jsonb
language plpgsql security definer
set search_path=public
as $$
declare
  reward_coins bigint;
begin
  if auth.uid() is null then
    return jsonb_build_object('success',false,'message','Нужно войти');
  end if;

  select coins into reward_coins
  from public.edeo_reward_grants
  where id=p_grant_id and is_active=true;

  if not found then
    return jsonb_build_object('success',false,'message','Подарок недоступен');
  end if;

  insert into public.edeo_reward_claims(grant_id,user_id)
  values(p_grant_id,auth.uid())
  on conflict do nothing;

  if not found then
    return jsonb_build_object('success',false,'message','Подарок уже получен');
  end if;

  update public.game_stats
  set coins=coins+reward_coins
  where user_id=auth.uid();

  if not found then
    insert into public.game_stats(user_id,coins)
    values(auth.uid(),reward_coins);
  end if;

  return jsonb_build_object('success',true,'coins',reward_coins);
end;
$$;

grant execute on function public.edeo_is_owner() to authenticated;
grant execute on function public.edeo_claim_daily_reward() to authenticated;
grant execute on function public.edeo_owner_grant_all(text,text,bigint) to authenticated;
grant execute on function public.edeo_claim_owner_reward(uuid) to authenticated;
