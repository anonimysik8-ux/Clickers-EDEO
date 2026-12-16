create extension if not exists pgcrypto;

create table if not exists public.edeo_daily_claims(
 user_id uuid not null,
 claim_date date not null default current_date,
 claimed_at timestamptz not null default now(),
 primary key(user_id,claim_date)
);

create table if not exists public.edeo_reward_grants(
 id uuid primary key default gen_random_uuid(),
 title text not null,
 description text default '',
 coins bigint not null default 0 check(coins>=0),
 created_by uuid not null,
 created_at timestamptz not null default now(),
 is_active boolean not null default true
);

create table if not exists public.edeo_reward_claims(
 id uuid primary key default gen_random_uuid(),
 grant_id uuid not null references public.edeo_reward_grants(id) on delete cascade,
 user_id uuid not null,
 claimed_at timestamptz default null,
 unique(grant_id,user_id)
);

alter table public.edeo_reward_claims add column if not exists claimed_at timestamptz default null;
alter table public.edeo_reward_claims alter column claimed_at drop not null;
alter table public.edeo_reward_claims alter column claimed_at set default null;

alter table public.edeo_daily_claims enable row level security;
alter table public.edeo_reward_grants enable row level security;
alter table public.edeo_reward_claims enable row level security;

drop policy if exists edeo_daily_read on public.edeo_daily_claims;
create policy edeo_daily_read on public.edeo_daily_claims
for select to authenticated using(user_id=auth.uid());

drop policy if exists edeo_claims_read on public.edeo_reward_claims;
create policy edeo_claims_read on public.edeo_reward_claims
for select to authenticated using(user_id=auth.uid());

drop policy if exists edeo_grants_read on public.edeo_reward_grants;
create policy edeo_grants_read on public.edeo_reward_grants
for select to authenticated using(
 exists(select 1 from public.edeo_reward_claims c
 where c.grant_id=id and c.user_id=auth.uid())
);

create or replace function public.edeo_is_owner()
returns boolean language sql stable security definer set search_path=public
as $$
 select exists(select 1 from public.profiles
 where id=auth.uid() and lower(role)='owner');
$$;

create or replace function public.edeo_claim_daily_reward()
returns jsonb language plpgsql security definer set search_path=public
as $$
begin
 if auth.uid() is null then raise exception 'Нужно войти'; end if;
 insert into public.edeo_daily_claims(user_id,claim_date)
 values(auth.uid(),current_date) on conflict do nothing;
 if not found then return jsonb_build_object('success',false,'message','Сегодняшняя награда уже получена'); end if;
 update public.game_stats set coins=coalesce(coins,0)+100 where user_id=auth.uid();
 if not found then insert into public.game_stats(user_id,coins) values(auth.uid(),100); end if;
 return jsonb_build_object('success',true,'coins',100,'message','Получено 100 монет');
end;
$$;

create or replace function public.edeo_owner_grant_all(p_title text,p_description text,p_coins bigint)
returns jsonb language plpgsql security definer set search_path=public
as $$
declare gid uuid; n integer;
begin
 if not public.edeo_is_owner() then raise exception 'Только OWNER'; end if;
 if coalesce(trim(p_title),'')='' or p_coins<0 then raise exception 'Неверные данные'; end if;
 insert into public.edeo_reward_grants(title,description,coins,created_by)
 values(p_title,p_description,p_coins,auth.uid()) returning id into gid;
 insert into public.edeo_reward_claims(grant_id,user_id)
 select gid,id from public.profiles on conflict do nothing;
 get diagnostics n=row_count;
 return jsonb_build_object('success',true,'players',n,'message','Подарок отправлен игрокам');
end;
$$;

create or replace function public.edeo_claim_owner_reward(p_claim_id uuid)
returns jsonb language plpgsql security definer set search_path=public
as $$
declare amount bigint;
begin
 if auth.uid() is null then raise exception 'Нужно войти'; end if;
 update public.edeo_reward_claims
 set claimed_at=now()
 where id=p_claim_id and user_id=auth.uid() and claimed_at is null;
 if not found then return jsonb_build_object('success',false,'message','Подарок уже получен или недоступен'); end if;
 select g.coins into amount
 from public.edeo_reward_claims c join public.edeo_reward_grants g on g.id=c.grant_id
 where c.id=p_claim_id;
 update public.game_stats set coins=coalesce(coins,0)+amount where user_id=auth.uid();
 if not found then insert into public.game_stats(user_id,coins) values(auth.uid(),amount); end if;
 return jsonb_build_object('success',true,'message','Подарок получен','coins',amount);
end;
$$;

create or replace function public.edeo_owner_set_role_email(p_email text,p_role text)
returns jsonb language plpgsql security definer set search_path=public,auth
as $$
declare uid uuid;
begin
 if not public.edeo_is_owner() then raise exception 'Только OWNER'; end if;
 if lower(p_role) not in ('player','helper','moderator','admin','owner') then raise exception 'Недопустимая роль'; end if;
 select id into uid from auth.users where lower(email)=lower(trim(p_email)) limit 1;
 if uid is null then raise exception 'Пользователь с таким email не найден'; end if;
 update public.profiles set role=lower(p_role) where id=uid;
 if not found then raise exception 'Профиль пользователя не найден'; end if;
 return jsonb_build_object('success',true,'message','Роль обновлена');
end;
$$;

create or replace function public.edeo_owner_give_coins(p_email text,p_coins bigint)
returns jsonb language plpgsql security definer set search_path=public,auth
as $$
declare uid uuid; n integer:=0; r record;
begin
 if not public.edeo_is_owner() then raise exception 'Только OWNER'; end if;
 if p_coins<0 then raise exception 'Количество не может быть отрицательным'; end if;
 if p_email is null then
  for r in select id from public.profiles loop
   update public.game_stats set coins=coalesce(coins,0)+p_coins where user_id=r.id;
   if not found then insert into public.game_stats(user_id,coins) values(r.id,p_coins); end if;
   n:=n+1;
  end loop;
 else
  select id into uid from auth.users where lower(email)=lower(trim(p_email)) limit 1;
  if uid is null then raise exception 'Email не найден'; end if;
  if not exists(select 1 from public.profiles where id=uid) then raise exception 'Профиль не найден'; end if;
  update public.game_stats set coins=coalesce(coins,0)+p_coins where user_id=uid;
  if not found then insert into public.game_stats(user_id,coins) values(uid,p_coins); end if;
  n:=1;
 end if;
 return jsonb_build_object('success',true,'players',n,'message','Монеты выданы');
end;
$$;

create or replace function public.edeo_owner_gift_email(p_email text,p_title text,p_description text,p_coins bigint)
returns jsonb language plpgsql security definer set search_path=public,auth
as $$
declare uid uuid; gid uuid;
begin
 if not public.edeo_is_owner() then raise exception 'Только OWNER'; end if;
 if coalesce(trim(p_title),'')='' or p_coins<0 then raise exception 'Неверные данные'; end if;
 select id into uid from auth.users where lower(email)=lower(trim(p_email)) limit 1;
 if uid is null then raise exception 'Email не найден'; end if;
 if not exists(select 1 from public.profiles where id=uid) then raise exception 'Профиль не найден'; end if;
 insert into public.edeo_reward_grants(title,description,coins,created_by)
 values(p_title,p_description,p_coins,auth.uid()) returning id into gid;
 insert into public.edeo_reward_claims(grant_id,user_id) values(gid,uid);
 return jsonb_build_object('success',true,'message','Индивидуальный подарок отправлен');
end;
$$;

drop policy if exists edeo_chat_read on public.chat_messages;
create policy edeo_chat_read on public.chat_messages
for select to authenticated using(true);

drop policy if exists edeo_chat_insert on public.chat_messages;
create policy edeo_chat_insert on public.chat_messages
for insert to authenticated with check(user_id=auth.uid());

grant execute on function public.edeo_is_owner() to authenticated;
grant execute on function public.edeo_claim_daily_reward() to authenticated;
grant execute on function public.edeo_owner_grant_all(text,text,bigint) to authenticated;
grant execute on function public.edeo_claim_owner_reward(uuid) to authenticated;
grant execute on function public.edeo_owner_set_role_email(text,text) to authenticated;
grant execute on function public.edeo_owner_give_coins(text,bigint) to authenticated;
grant execute on function public.edeo_owner_gift_email(text,text,text,bigint) to authenticated;
