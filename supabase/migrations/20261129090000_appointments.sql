-- =====================================================================
-- Phase 3 step 1: appointment booking.
--
-- Settings (each salon sets its own)
--   * booking_settings: time step (10/15/30/60 min) and how long before
--     an appointment reminders go out (0 = off). Owners and admins.
--   * location_hours: opening hours per location per weekday; a weekday
--     with no row is closed. Owners, admins and managers.
--   * member_schedules: which weekdays/hours each team member works, and
--     where. Owners, admins and managers.
--   * clients: whether the owner wants reminders by email, and whether
--     they've agreed to texts (texting needs consent, so it's off unless
--     ticked, with the time it was ticked).
--
-- Appointments
--   * One row per pet. Pets booked together share a group_id; repeat
--     bookings share a series_id. Each one can be moved or cancelled on
--     its own.
--   * Planned services with quoted prices (copied from the menu).
--   * Appointments are plans, so they can be edited; they're never
--     deleted. Cancelling needs a reason.
--   * Booking: owners, admins, managers, front desk and groomers, at
--     locations they work at. Everyone in the business can view.
--   * Double-booking, days off and closed hours are warned about in the
--     app, not blocked.
-- =====================================================================

-- ---------------------------------------------------------------------
-- Settings
-- ---------------------------------------------------------------------
create table public.booking_settings (
  organization_id     uuid primary key references public.organizations (id) on delete restrict,
  slot_minutes        smallint not null default 15 check (slot_minutes in (10, 15, 30, 60)),
  reminder_lead_hours smallint not null default 24 check (reminder_lead_hours between 0 and 168),
  updated_at          timestamptz not null default now()
);

create table public.location_hours (
  id               uuid primary key default gen_random_uuid(),
  organization_id  uuid not null references public.organizations (id) on delete restrict,
  location_id      uuid not null,
  weekday          smallint not null check (weekday between 0 and 6), -- 0 = Sunday
  opens_at         time not null,
  closes_at        time not null,
  unique (location_id, weekday),
  foreign key (organization_id, location_id) references public.locations (organization_id, id) on delete restrict,
  check (closes_at > opens_at)
);

create table public.member_schedules (
  id               uuid primary key default gen_random_uuid(),
  organization_id  uuid not null references public.organizations (id) on delete restrict,
  member_id        uuid not null,
  location_id      uuid not null,
  weekday          smallint not null check (weekday between 0 and 6),
  starts_at        time not null,
  ends_at          time not null,
  unique (member_id, weekday),
  foreign key (organization_id, member_id)   references public.organization_members (organization_id, id) on delete restrict,
  foreign key (organization_id, location_id) references public.locations (organization_id, id) on delete restrict,
  check (ends_at > starts_at)
);

create index location_hours_org_idx      on public.location_hours (organization_id, location_id);
create index member_schedules_org_idx    on public.member_schedules (organization_id, member_id);
create index member_schedules_loc_idx    on public.member_schedules (organization_id, location_id);

alter table public.clients
  add column email_reminders boolean not null default true,
  add column text_reminders  boolean not null default false,
  add column text_consent_at timestamptz;
grant insert (email_reminders, text_reminders), update (email_reminders, text_reminders) on public.clients to authenticated;

-- Record when text consent was given (and clear it when withdrawn).
create function private.track_text_consent()
returns trigger
language plpgsql
set search_path = ''
as $fn$
begin
  if new.text_reminders and (tg_op = 'INSERT' or not old.text_reminders) then
    new.text_consent_at := now();
  elsif not new.text_reminders then
    new.text_consent_at := null;
  end if;
  return new;
end;
$fn$;

create trigger clients_text_consent before insert or update on public.clients
  for each row execute function private.track_text_consent();

-- ---------------------------------------------------------------------
-- Appointments
-- ---------------------------------------------------------------------
create type public.appointment_status as enum ('booked', 'checked_in', 'completed', 'cancelled', 'no_show');

create table public.appointment_series (
  id               uuid primary key default gen_random_uuid(),
  organization_id  uuid not null references public.organizations (id) on delete restrict,
  interval_weeks   smallint not null check (interval_weeks between 1 and 52),
  created_by       uuid references auth.users (id) on delete set null default auth.uid(),
  created_at       timestamptz not null default now(),
  unique (organization_id, id)
);

create table public.appointments (
  id                 uuid primary key default gen_random_uuid(),
  organization_id    uuid not null references public.organizations (id) on delete restrict,
  location_id        uuid not null,
  pet_id             uuid not null,
  groomer_member_id  uuid,
  starts_at          timestamptz not null,
  ends_at            timestamptz not null,
  status             public.appointment_status not null default 'booked',
  group_id           uuid,
  series_id          uuid,
  notes              text check (notes is null or char_length(notes) <= 1000),
  cancel_reason      text check (cancel_reason is null or char_length(btrim(cancel_reason)) between 1 and 300),
  visit_id           uuid,
  created_by         uuid references auth.users (id) on delete set null default auth.uid(),
  created_at         timestamptz not null default now(),
  updated_at         timestamptz not null default now(),
  unique (organization_id, id),
  foreign key (organization_id, location_id)       references public.locations (organization_id, id) on delete restrict,
  foreign key (organization_id, pet_id)            references public.pets (organization_id, id) on delete restrict,
  foreign key (organization_id, groomer_member_id) references public.organization_members (organization_id, id) on delete restrict,
  foreign key (organization_id, series_id)         references public.appointment_series (organization_id, id) on delete restrict,
  foreign key (organization_id, visit_id)          references public.grooming_visits (organization_id, id) on delete restrict,
  check (ends_at > starts_at and ends_at <= starts_at + interval '16 hours'),
  check (starts_at >= timestamptz '2020-01-01'),
  check ((status = 'cancelled') = (cancel_reason is not null))
);

create index appointments_day_idx        on public.appointments (organization_id, location_id, starts_at);
create index appointments_pet_idx        on public.appointments (organization_id, pet_id, starts_at);
create index appointments_pet_id_idx     on public.appointments (pet_id);
create index appointments_groomer_idx    on public.appointments (organization_id, groomer_member_id, starts_at);
create index appointments_location_idx   on public.appointments (organization_id, location_id);
create index appointments_group_idx      on public.appointments (group_id);
create index appointments_series_idx     on public.appointments (organization_id, series_id);
create index appointments_visit_idx      on public.appointments (organization_id, visit_id);
create index appointments_created_by_idx on public.appointments (created_by);

create table public.appointment_services (
  id               uuid primary key default gen_random_uuid(),
  organization_id  uuid not null references public.organizations (id) on delete restrict,
  appointment_id   uuid not null,
  service_id       uuid,
  name             text not null check (char_length(btrim(name)) between 1 and 80),
  price_cents      integer check (price_cents is null or price_cents between 0 and 10000000),
  position         smallint not null default 0 check (position between 0 and 99),
  foreign key (organization_id, appointment_id) references public.appointments (organization_id, id) on delete cascade,
  foreign key (organization_id, service_id)     references public.services (organization_id, id) on delete restrict
);

create index appointment_services_appt_idx    on public.appointment_services (organization_id, appointment_id, position);
create index appointment_services_appt_id_idx on public.appointment_services (appointment_id);
create index appointment_services_service_idx on public.appointment_services (organization_id, service_id);

-- A linked visit must be for the same pet.
create function private.check_appointment()
returns trigger
language plpgsql
set search_path = ''
as $fn$
begin
  if new.visit_id is not null and not exists (
    select 1 from public.grooming_visits v where v.id = new.visit_id and v.pet_id = new.pet_id
  ) then
    raise exception 'That visit is for a different pet.' using errcode = '22023';
  end if;
  return new;
end;
$fn$;

create trigger appointments_check before insert or update on public.appointments
  for each row execute function private.check_appointment();
create trigger appointments_updated_at before update on public.appointments
  for each row execute function private.set_updated_at();
create trigger booking_settings_updated_at before update on public.booking_settings
  for each row execute function private.set_updated_at();

create trigger appointments_audit after insert or update or delete on public.appointments
  for each row execute function private.audit_row_change();
create trigger appointment_services_audit after insert or update or delete on public.appointment_services
  for each row execute function private.audit_row_change();
create trigger booking_settings_audit after insert or update or delete on public.booking_settings
  for each row execute function private.audit_row_change();
create trigger location_hours_audit after insert or update or delete on public.location_hours
  for each row execute function private.audit_row_change();
create trigger member_schedules_audit after insert or update or delete on public.member_schedules
  for each row execute function private.audit_row_change();

-- ---------------------------------------------------------------------
-- Privileges and rules
-- ---------------------------------------------------------------------
revoke all on public.booking_settings, public.location_hours, public.member_schedules,
              public.appointment_series, public.appointments, public.appointment_services from anon, authenticated;
grant select on public.booking_settings, public.location_hours, public.member_schedules,
                public.appointment_series, public.appointments, public.appointment_services to authenticated;

grant insert (organization_id, slot_minutes, reminder_lead_hours), update (slot_minutes, reminder_lead_hours)
  on public.booking_settings to authenticated;
grant insert (organization_id, location_id, weekday, opens_at, closes_at), delete on public.location_hours to authenticated;
grant insert (organization_id, member_id, location_id, weekday, starts_at, ends_at), delete on public.member_schedules to authenticated;
grant insert (organization_id, interval_weeks) on public.appointment_series to authenticated;
grant insert (organization_id, location_id, pet_id, groomer_member_id, starts_at, ends_at, group_id, series_id, notes)
  on public.appointments to authenticated;
grant update (location_id, groomer_member_id, starts_at, ends_at, status, notes, cancel_reason, visit_id)
  on public.appointments to authenticated;
grant insert (organization_id, appointment_id, service_id, name, price_cents, position), delete
  on public.appointment_services to authenticated;

alter table public.booking_settings     enable row level security;
alter table public.location_hours       enable row level security;
alter table public.member_schedules     enable row level security;
alter table public.appointment_series   enable row level security;
alter table public.appointments         enable row level security;
alter table public.appointment_services enable row level security;

create policy "Members can view booking settings" on public.booking_settings for select to authenticated
  using (private.is_member(organization_id));
create policy "Owners and admins can add booking settings" on public.booking_settings for insert to authenticated
  with check (private.has_role(organization_id, array['owner', 'admin']::public.member_role[]));
create policy "Owners and admins can change booking settings" on public.booking_settings for update to authenticated
  using (private.has_role(organization_id, array['owner', 'admin']::public.member_role[]))
  with check (private.has_role(organization_id, array['owner', 'admin']::public.member_role[]));

create policy "Members can view opening hours" on public.location_hours for select to authenticated
  using (private.is_member(organization_id));
create policy "Managers can set opening hours" on public.location_hours for insert to authenticated
  with check (private.has_role(organization_id, array['owner', 'admin', 'manager']::public.member_role[]));
create policy "Managers can clear opening hours" on public.location_hours for delete to authenticated
  using (private.has_role(organization_id, array['owner', 'admin', 'manager']::public.member_role[]));

create policy "Members can view schedules" on public.member_schedules for select to authenticated
  using (private.is_member(organization_id));
create policy "Managers can set schedules" on public.member_schedules for insert to authenticated
  with check (private.has_role(organization_id, array['owner', 'admin', 'manager']::public.member_role[]));
create policy "Managers can clear schedules" on public.member_schedules for delete to authenticated
  using (private.has_role(organization_id, array['owner', 'admin', 'manager']::public.member_role[]));

create policy "Members can view series" on public.appointment_series for select to authenticated
  using (private.is_member(organization_id));
create policy "Bookers can start a series" on public.appointment_series for insert to authenticated
  with check (private.has_role(organization_id, array['owner', 'admin', 'manager', 'front_desk', 'groomer']::public.member_role[]));

create policy "Members can view appointments" on public.appointments for select to authenticated
  using (private.is_member(organization_id));
create policy "Bookers can add appointments at their locations" on public.appointments for insert to authenticated
  with check (
    private.has_role(organization_id, array['owner', 'admin', 'manager', 'front_desk', 'groomer']::public.member_role[])
    and private.can_access_location(organization_id, location_id)
    and created_by = (select auth.uid())
  );
create policy "Bookers can change appointments at their locations" on public.appointments for update to authenticated
  using (
    private.has_role(organization_id, array['owner', 'admin', 'manager', 'front_desk', 'groomer']::public.member_role[])
    and private.can_access_location(organization_id, location_id)
  )
  with check (
    private.has_role(organization_id, array['owner', 'admin', 'manager', 'front_desk', 'groomer']::public.member_role[])
    and private.can_access_location(organization_id, location_id)
  );

create policy "Members can view appointment services" on public.appointment_services for select to authenticated
  using (private.is_member(organization_id));
create policy "Bookers can plan services" on public.appointment_services for insert to authenticated
  with check (exists (
    select 1 from public.appointments a
    where a.id = appointment_id and a.organization_id = appointment_services.organization_id
      and private.has_role(a.organization_id, array['owner', 'admin', 'manager', 'front_desk', 'groomer']::public.member_role[])
      and private.can_access_location(a.organization_id, a.location_id)
  ));
create policy "Bookers can replace planned services" on public.appointment_services for delete to authenticated
  using (exists (
    select 1 from public.appointments a
    where a.id = appointment_id and a.organization_id = appointment_services.organization_id
      and private.has_role(a.organization_id, array['owner', 'admin', 'manager', 'front_desk', 'groomer']::public.member_role[])
      and private.can_access_location(a.organization_id, a.location_id)
  ));

-- ---------------------------------------------------------------------
-- Replace a location's opening hours / a member's schedule in one step.
-- p_hours: [{"weekday": 0-6, "opens_at": "09:00", "closes_at": "17:00"}, ...]
-- p_days:  [{"weekday": 0-6, "location_id": uuid, "starts_at": "09:00", "ends_at": "17:00"}, ...]
-- Run as the caller, so the rules above apply.
-- ---------------------------------------------------------------------
create function public.set_location_hours(p_location_id uuid, p_hours jsonb)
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
  delete from public.location_hours where location_id = p_location_id;
  for v_day in select * from jsonb_array_elements(coalesce(p_hours, '[]'::jsonb)) loop
    insert into public.location_hours (organization_id, location_id, weekday, opens_at, closes_at)
    values (v_org, p_location_id, (v_day ->> 'weekday')::smallint, (v_day ->> 'opens_at')::time, (v_day ->> 'closes_at')::time);
  end loop;
end;
$fn$;

create function public.set_member_schedule(p_member_id uuid, p_days jsonb)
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
  delete from public.member_schedules where member_id = p_member_id;
  for v_day in select * from jsonb_array_elements(coalesce(p_days, '[]'::jsonb)) loop
    insert into public.member_schedules (organization_id, member_id, location_id, weekday, starts_at, ends_at)
    values (v_org, p_member_id, (v_day ->> 'location_id')::uuid, (v_day ->> 'weekday')::smallint,
            (v_day ->> 'starts_at')::time, (v_day ->> 'ends_at')::time);
  end loop;
end;
$fn$;

-- ---------------------------------------------------------------------
-- Book one or more pets together, optionally repeating.
-- p_pets: [{"pet_id": uuid, "groomer_member_id": uuid|null, "minutes": int,
--           "services": [{"service_id": uuid|null, "name": text, "price_cents": int|null}]}]
-- Every pet starts at p_starts_at (the drop-off time). With p_repeat_count
-- > 1, the same booking repeats every p_repeat_weeks weeks.
-- Returns the group id of the first booking.
-- ---------------------------------------------------------------------
create function public.book_appointments(
  p_organization_id uuid,
  p_location_id     uuid,
  p_starts_at       timestamptz,
  p_notes           text,
  p_pets            jsonb,
  p_repeat_weeks    integer,
  p_repeat_count    integer
)
returns uuid
language plpgsql
security invoker
set search_path = ''
as $fn$
declare
  v_series uuid;
  v_group  uuid;
  v_first  uuid;
  v_pet    jsonb;
  v_svc    jsonb;
  v_appt   uuid;
  v_start  timestamptz;
  v_pos    int;
  v_n      int;
  v_count  int := greatest(coalesce(p_repeat_count, 1), 1);
begin
  if jsonb_typeof(coalesce(p_pets, '[]'::jsonb)) <> 'array' or jsonb_array_length(coalesce(p_pets, '[]'::jsonb)) = 0 then
    raise exception 'Choose at least one pet.' using errcode = '22023';
  end if;
  if jsonb_array_length(p_pets) > 10 then
    raise exception 'Book at most 10 pets together.' using errcode = '22023';
  end if;
  if v_count > 26 then
    raise exception 'Repeat at most 26 times.' using errcode = '22023';
  end if;
  if v_count > 1 then
    if p_repeat_weeks is null or p_repeat_weeks not between 1 and 52 then
      raise exception 'Choose how many weeks apart the repeats are.' using errcode = '22023';
    end if;
    insert into public.appointment_series (organization_id, interval_weeks)
    values (p_organization_id, p_repeat_weeks) returning id into v_series;
  end if;

  for v_n in 0 .. v_count - 1 loop
    v_group := gen_random_uuid();
    if v_n = 0 then v_first := v_group; end if;
    v_start := p_starts_at + make_interval(weeks => v_n * coalesce(p_repeat_weeks, 0));

    for v_pet in select * from jsonb_array_elements(p_pets) loop
      insert into public.appointments (organization_id, location_id, pet_id, groomer_member_id, starts_at, ends_at,
                                       group_id, series_id, notes)
      values (p_organization_id, p_location_id, (v_pet ->> 'pet_id')::uuid, nullif(v_pet ->> 'groomer_member_id', '')::uuid,
              v_start, v_start + make_interval(mins => greatest(coalesce((v_pet ->> 'minutes')::int, 60), 5)),
              v_group, v_series, nullif(btrim(p_notes), ''))
      returning id into v_appt;

      v_pos := 0;
      for v_svc in select * from jsonb_array_elements(coalesce(v_pet -> 'services', '[]'::jsonb)) loop
        insert into public.appointment_services (organization_id, appointment_id, service_id, name, price_cents, position)
        values (p_organization_id, v_appt, nullif(v_svc ->> 'service_id', '')::uuid,
                btrim(coalesce(v_svc ->> 'name', 'Service')), (v_svc ->> 'price_cents')::integer, v_pos);
        v_pos := v_pos + 1;
      end loop;
    end loop;
  end loop;

  return v_first;
end;
$fn$;

-- Change one appointment (time, groomer, services, notes). With
-- p_move_group, other pets in the same booking move by the same amount.
create function public.update_appointment(
  p_appointment_id    uuid,
  p_location_id       uuid,
  p_groomer_member_id uuid,
  p_starts_at         timestamptz,
  p_ends_at           timestamptz,
  p_notes             text,
  p_services          jsonb,
  p_move_group        boolean
)
returns void
language plpgsql
security invoker
set search_path = ''
as $fn$
declare
  v_old  public.appointments;
  v_svc  jsonb;
  v_pos  int := 0;
begin
  select * into v_old from public.appointments where id = p_appointment_id;
  if v_old.id is null then
    raise exception 'Appointment not found.' using errcode = 'P0002';
  end if;
  if v_old.status not in ('booked', 'checked_in') then
    raise exception 'Finished or cancelled appointments can''t be changed.' using errcode = 'P0001';
  end if;

  update public.appointments
  set location_id = p_location_id, groomer_member_id = p_groomer_member_id,
      starts_at = p_starts_at, ends_at = p_ends_at, notes = nullif(btrim(p_notes), '')
  where id = p_appointment_id;
  if not found then
    raise exception 'Your role or locations don''t allow changing this appointment.' using errcode = '42501';
  end if;

  if p_move_group and v_old.group_id is not null and p_starts_at <> v_old.starts_at then
    update public.appointments
    set starts_at = starts_at + (p_starts_at - v_old.starts_at),
        ends_at   = ends_at + (p_starts_at - v_old.starts_at),
        location_id = p_location_id
    where group_id = v_old.group_id and id <> p_appointment_id and status in ('booked', 'checked_in');
  end if;

  delete from public.appointment_services where appointment_id = p_appointment_id;
  for v_svc in select * from jsonb_array_elements(coalesce(p_services, '[]'::jsonb)) loop
    insert into public.appointment_services (organization_id, appointment_id, service_id, name, price_cents, position)
    values (v_old.organization_id, p_appointment_id, nullif(v_svc ->> 'service_id', '')::uuid,
            btrim(coalesce(v_svc ->> 'name', 'Service')), (v_svc ->> 'price_cents')::integer, v_pos);
    v_pos := v_pos + 1;
  end loop;
end;
$fn$;

revoke execute on function public.set_location_hours, public.set_member_schedule,
                           public.book_appointments, public.update_appointment from public, anon;
grant execute on function public.set_location_hours, public.set_member_schedule,
                          public.book_appointments, public.update_appointment to authenticated;
