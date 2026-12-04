-- Refuse (rather than silently do nothing) when someone without the right
-- role tries to change opening hours or a team member's schedule.
-- Row-level security already blocked the writes; this makes the refusal
-- explicit, including when an empty list is sent.

create or replace function public.set_location_hours(p_location_id uuid, p_hours jsonb)
returns void
language plpgsql
security invoker
set search_path = ''
as $fn$
declare
  v_org uuid;
  v_day jsonb;
begin
  select organization_id into v_org from public.locations where id = p_location_id;
  if v_org is null then
    raise exception 'Location not found.' using errcode = 'P0002';
  end if;
  if not private.has_role(v_org, array['owner', 'admin', 'manager']::public.member_role[]) then
    raise exception 'Only owners, admins and managers can change opening hours.' using errcode = '42501';
  end if;
  delete from public.location_hours where location_id = p_location_id;
  for v_day in select * from jsonb_array_elements(coalesce(p_hours, '[]'::jsonb)) loop
    insert into public.location_hours (organization_id, location_id, weekday, opens_at, closes_at)
    values (v_org, p_location_id, (v_day ->> 'weekday')::smallint, (v_day ->> 'opens_at')::time, (v_day ->> 'closes_at')::time);
  end loop;
end;
$fn$;

create or replace function public.set_member_schedule(p_member_id uuid, p_days jsonb)
returns void
language plpgsql
security invoker
set search_path = ''
as $fn$
declare
  v_org uuid;
  v_day jsonb;
begin
  select organization_id into v_org from public.organization_members where id = p_member_id;
  if v_org is null then
    raise exception 'Team member not found.' using errcode = 'P0002';
  end if;
  if not private.has_role(v_org, array['owner', 'admin', 'manager']::public.member_role[]) then
    raise exception 'Only owners, admins and managers can change schedules.' using errcode = '42501';
  end if;
  delete from public.member_schedules where member_id = p_member_id;
  for v_day in select * from jsonb_array_elements(coalesce(p_days, '[]'::jsonb)) loop
    insert into public.member_schedules (organization_id, member_id, location_id, weekday, starts_at, ends_at)
    values (v_org, p_member_id, (v_day ->> 'location_id')::uuid, (v_day ->> 'weekday')::smallint,
            (v_day ->> 'starts_at')::time, (v_day ->> 'ends_at')::time);
  end loop;
end;
$fn$;
