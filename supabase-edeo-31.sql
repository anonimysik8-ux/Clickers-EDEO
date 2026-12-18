create table if not exists public.edeo_mission_claims(
 user_id uuid not null,
 mission_code text not null,
 claim_date date not null,
 claimed_at timestamptz not null default now(),
 primary key(user_id,mission_code,claim_date)
);

alter table public.edeo_mission_claims enable row level security;

drop policy if exists edeo_mission_read on public.edeo_mission_claims;
create policy edeo_mission_read on public.edeo_mission_claims
for select to authenticated using(user_id=auth.uid());

create or replace function public.edeo_claim_mission(p_code text)
returns jsonb
language plpgsql
security definer
set search_path=public
as $$
declare
 uid uuid:=auth.uid();
 c bigint;
 b bigint;
 reward bigint;
 d date;
 daily boolean:=false;
begin
 if uid is null then raise exception 'Нужно войти'; end if;

 select coalesce(clicks,0),coalesce(coins,0)
 into c,b from public.game_stats where user_id=uid;

 if not found then c:=0; b:=0; end if;

 case p_code
  when 'daily_login' then reward:=25; daily:=true;
  when 'clicks_100' then
   if c<100 then raise exception 'Нужно сделать 100 кликов'; end if;
   reward:=100;
  when 'clicks_1000' then
   if c<1000 then raise exception 'Нужно сделать 1000 кликов'; end if;
   reward:=500;
  when 'coins_1000' then
   if b<1000 then raise exception 'Нужно накопить 1000 монет'; end if;
   reward:=150;
  else raise exception 'Неизвестное задание';
 end case;

 d:=case when daily then current_date else date '2000-01-01' end;

 insert into public.edeo_mission_claims(user_id,mission_code,claim_date)
 values(uid,p_code,d) on conflict do nothing;

 if not found then
  return jsonb_build_object('success',false,'message','Это задание уже получено');
 end if;

 update public.game_stats
 set coins=coalesce(coins,0)+reward
 where user_id=uid;

 if not found then
  insert into public.game_stats(user_id,coins)
  values(uid,reward);
 end if;

 return jsonb_build_object(
  'success',true,
  'coins',reward,
  'message','Получено '+reward::text+' монет!'
 );
end;
$$;

grant execute on function public.edeo_claim_mission(text) to authenticated;
