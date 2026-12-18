-- Clickers EDEO: исправления профиля, ежедневной награды, магазина и публикаций.

-- Запрет одинаковых имён без изменения уже существующих профилей.
create or replace function public.edeo_check_unique_username()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
begin
 if new.username is null or trim(new.username)='' then
  raise exception 'Имя пользователя не может быть пустым';
 end if;

 perform pg_advisory_xact_lock(hashtext(lower(trim(new.username))));

 if exists(
  select 1 from public.profiles p
  where lower(trim(p.username))=lower(trim(new.username))
    and p.id<>new.id
 ) then
  raise exception 'Это имя уже занято';
 end if;

 new.username=trim(new.username);
 return new;
end;
$$;

drop trigger if exists edeo_unique_username on public.profiles;
create trigger edeo_unique_username
before insert or update of username on public.profiles
for each row execute function public.edeo_check_unique_username();

-- Статус ежедневной награды по дате базы данных.
create or replace function public.edeo_daily_status()
returns boolean
language sql
stable
security definer
set search_path = public
as $$
 select exists(
  select 1 from public.edeo_daily_claims
  where user_id=auth.uid() and claim_date=current_date
 );
$$;

-- Уровни и цены магазина для текущего игрока.
create or replace function public.edeo_get_upgrade_levels()
returns table(upgrade_id text, level integer, price bigint)
language plpgsql
security definer
set search_path = public
as $$
begin
 if auth.uid() is null then raise exception 'Нужно войти'; end if;

 return query
 select u.id,
        coalesce(l.level,0)::integer,
        floor(u.base_cost * power(u.scale,coalesce(l.level,0)))::bigint
 from (values
  ('power'::text,25::numeric,1.55::numeric),
  ('x2'::text,150::numeric,2.25::numeric),
  ('x3'::text,900::numeric,2.5::numeric),
  ('x5'::text,4500::numeric,2.8::numeric),
  ('x10'::text,20000::numeric,3::numeric)
 ) as u(id,base_cost,scale)
 left join public.upgrade_levels l
  on l.user_id=auth.uid() and l.upgrade_id=u.id
 order by case u.id
  when 'power' then 1 when 'x2' then 2 when 'x3' then 3
  when 'x5' then 4 else 5 end;
end;
$$;

grant execute on function public.edeo_daily_status() to authenticated;
grant execute on function public.edeo_get_upgrade_levels() to authenticated;

-- Только OWNER может публиковать новости.
drop policy if exists news_owner_insert on public.app_news;
create policy news_owner_insert on public.app_news
for insert to authenticated
with check (
 exists(
  select 1 from public.profiles
  where id=auth.uid() and lower(role)='owner'
 )
);

-- ПОЛНЫЙ СБРОС ИГРОВОЙ СТАТИСТИКИ ВСЕМ ИГРОКАМ.
-- Аккаунты, пароли, профили, имена, роли, чат и новости не затрагиваются.
update public.game_stats
set clicks=0, coins=0, power=1, multiplier=1;

delete from public.upgrade_levels;
