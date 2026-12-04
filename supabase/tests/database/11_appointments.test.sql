-- Appointment booking, opening hours, schedules and reminder consent.
-- Runs inside a transaction and rolls back, so no test data is kept.
begin;
create extension if not exists pgtap with schema extensions;

select plan(22);

-- ---------------------------------------------------------------------
-- Fixtures
-- ---------------------------------------------------------------------
insert into auth.users (id, email, aud, role, email_confirmed_at) values
  ('b0000000-0000-0000-0000-000000000001', 'owner@test.invalid',   'authenticated', 'authenticated', now()),
  ('b0000000-0000-0000-0000-000000000002', 'desk@test.invalid',    'authenticated', 'authenticated', now()),
  ('b0000000-0000-0000-0000-000000000003', 'bather@test.invalid',  'authenticated', 'authenticated', now()),
  ('b0000000-0000-0000-0000-000000000004', 'groomer@test.invalid', 'authenticated', 'authenticated', now()),
  ('b0000000-0000-0000-0000-000000000005', 'owner-b@test.invalid', 'authenticated', 'authenticated', now());

set local role authenticated;
set local request.jwt.claims to '{"sub":"b0000000-0000-0000-0000-000000000001","role":"authenticated"}';
do $$ begin
  perform set_config('test.org', public.create_organization('Salon A', 'Main Street')::text, true);
end $$;
insert into public.locations (organization_id, name) values (current_setting('test.org')::uuid, 'Second Street');
set local request.jwt.claims to '{"sub":"b0000000-0000-0000-0000-000000000005","role":"authenticated"}';
do $$ begin
  perform set_config('test.org_b', public.create_organization('Salon B', 'Harbor')::text, true);
end $$;

reset role;
do $$ begin
  perform set_config('test.main',   (select id::text from public.locations where name = 'Main Street'), true);
  perform set_config('test.second', (select id::text from public.locations where name = 'Second Street'), true);
end $$;
insert into public.organization_members (organization_id, user_id, role, display_name) values
  (current_setting('test.org')::uuid, 'b0000000-0000-0000-0000-000000000002', 'front_desk', 'Dee'),
  (current_setting('test.org')::uuid, 'b0000000-0000-0000-0000-000000000003', 'bather',     'Ben'),
  (current_setting('test.org')::uuid, 'b0000000-0000-0000-0000-000000000004', 'groomer',    'Gina');
insert into public.member_locations (organization_id, member_id, location_id)
select organization_id, id, current_setting('test.main')::uuid from public.organization_members
where user_id in ('b0000000-0000-0000-0000-000000000002', 'b0000000-0000-0000-0000-000000000003', 'b0000000-0000-0000-0000-000000000004');
do $$ begin
  perform set_config('test.gina', (select id::text from public.organization_members where display_name = 'Gina'), true);
end $$;
insert into public.clients (id, organization_id, first_name) values
  ('ba000000-0000-0000-0000-000000000001', current_setting('test.org')::uuid,   'Maria'),
  ('bb000000-0000-0000-0000-000000000001', current_setting('test.org_b')::uuid, 'Bea');
insert into public.pets (id, organization_id, client_id, name) values
  ('ba000000-0000-0000-0000-0000000000d1', current_setting('test.org')::uuid,   'ba000000-0000-0000-0000-000000000001', 'Biscuit'),
  ('ba000000-0000-0000-0000-0000000000d2', current_setting('test.org')::uuid,   'ba000000-0000-0000-0000-000000000001', 'Pepper'),
  ('bb000000-0000-0000-0000-0000000000d1', current_setting('test.org_b')::uuid, 'bb000000-0000-0000-0000-000000000001', 'Bolt');
set local role authenticated;

-- ---------------------------------------------------------------------
-- Settings, hours and schedules
-- ---------------------------------------------------------------------
set local request.jwt.claims to '{"sub":"b0000000-0000-0000-0000-000000000001","role":"authenticated"}';

select lives_ok(
  format($$insert into public.booking_settings (organization_id, slot_minutes, reminder_lead_hours) values (%L, 30, 48)$$, current_setting('test.org')),
  'an owner can choose the time step and reminder timing');

select throws_ok(
  format($$update public.booking_settings set slot_minutes = 7 where organization_id = %L$$, current_setting('test.org')),
  '23514', null, 'the time step must be 10, 15, 30 or 60 minutes');

select lives_ok(
  format($$select public.set_location_hours(%L, '[{"weekday":1,"opens_at":"08:00","closes_at":"17:00"},{"weekday":2,"opens_at":"08:00","closes_at":"17:00"}]'::jsonb)$$,
         current_setting('test.main')),
  'an owner can set opening hours');

select throws_ok(
  format($$select public.set_location_hours(%L, '[{"weekday":3,"opens_at":"17:00","closes_at":"08:00"}]'::jsonb)$$, current_setting('test.main')),
  '23514', null, 'closing time must be after opening time');

select is((select count(*)::int from public.location_hours), 2, 'a rejected change keeps the old hours');

select lives_ok(
  format($$select public.set_member_schedule(%L, jsonb_build_array(jsonb_build_object('weekday', 1, 'location_id', %L, 'starts_at', '09:00', 'ends_at', '15:00')))$$,
         current_setting('test.gina'), current_setting('test.main')),
  'an owner can set a groomer''s working days');

-- Reminder consent
select is((select text_reminders from public.clients where first_name = 'Maria'), false, 'texting a client is off until they agree');
update public.clients set text_reminders = true where first_name = 'Maria';
select ok((select text_consent_at is not null from public.clients where first_name = 'Maria'), 'the time text consent was given is recorded');

-- ---------------------------------------------------------------------
-- Booking
-- ---------------------------------------------------------------------
set local request.jwt.claims to '{"sub":"b0000000-0000-0000-0000-000000000003","role":"authenticated"}';

select throws_ok(
  format($$select public.set_location_hours(%L, '[]'::jsonb)$$, current_setting('test.main')),
  '42501', null, 'a bather cannot change opening hours');

select throws_ok(
  format($$select public.book_appointments(%L, %L, now() + interval '1 day', null,
           jsonb_build_array(jsonb_build_object('pet_id', 'ba000000-0000-0000-0000-0000000000d1', 'minutes', 60)), null, 1)$$,
         current_setting('test.org'), current_setting('test.main')),
  '42501', null, 'a bather can view but not book appointments');

set local request.jwt.claims to '{"sub":"b0000000-0000-0000-0000-000000000002","role":"authenticated"}';

select lives_ok(
  format($$select set_config('test.group', public.book_appointments(%L, %L, date_trunc('hour', now()) + interval '1 day', 'Drop off at side door',
           jsonb_build_array(
             jsonb_build_object('pet_id', 'ba000000-0000-0000-0000-0000000000d1', 'groomer_member_id', %L, 'minutes', 90,
                                'services', jsonb_build_array(jsonb_build_object('name', 'Full groom', 'price_cents', 8500))),
             jsonb_build_object('pet_id', 'ba000000-0000-0000-0000-0000000000d2', 'minutes', 45)),
           6, 4)::text, true)$$,
         current_setting('test.org'), current_setting('test.main'), current_setting('test.gina')),
  'front desk can book two pets together, repeating every 6 weeks');

select is((select count(*)::int from public.appointments), 8, 'two pets times four repeats makes eight appointments');
select is((select count(distinct group_id)::int from public.appointments), 4, 'pets booked together share a booking each time');
select is((select count(distinct series_id)::int from public.appointments), 1, 'the repeats belong to one series');
select is(
  (select extract(epoch from (max(starts_at) - min(starts_at))) / 86400 from public.appointments)::int,
  126, 'the last repeat is 18 weeks after the first');
select is((select count(*)::int from public.appointment_services), 4, 'planned services are copied to every repeat');

select throws_ok(
  format($$select public.book_appointments(%L, %L, now() + interval '1 day', null,
           jsonb_build_array(jsonb_build_object('pet_id', 'ba000000-0000-0000-0000-0000000000d1', 'minutes', 60)), null, 1)$$,
         current_setting('test.org'), current_setting('test.second')),
  '42501', null, 'staff cannot book at a location they don''t work at');

-- Moving one pet moves the other pet in the same booking
select lives_ok(
  $$select public.update_appointment(a.id, a.location_id, a.groomer_member_id, a.starts_at + interval '1 hour', a.ends_at + interval '1 hour', a.notes, '[]'::jsonb, true)
    from public.appointments a where a.group_id = current_setting('test.group')::uuid and a.pet_id = 'ba000000-0000-0000-0000-0000000000d1'$$,
  'an appointment can be moved along with the rest of its booking');
select is(
  (select count(distinct starts_at)::int from public.appointments where group_id = current_setting('test.group')::uuid), 1,
  'both pets in the booking moved together');

select throws_ok(
  $$update public.appointments set status = 'cancelled' where group_id = current_setting('test.group')::uuid$$,
  '23514', null, 'cancelling needs a reason');

select throws_ok(
  $$delete from public.appointments$$,
  '42501', null, 'appointments cannot be deleted');

-- ---------------------------------------------------------------------
-- Another business
-- ---------------------------------------------------------------------
set local request.jwt.claims to '{"sub":"b0000000-0000-0000-0000-000000000005","role":"authenticated"}';
select is(
  (select count(*)::int from public.appointments) + (select count(*)::int from public.location_hours)
    + (select count(*)::int from public.member_schedules),
  0, 'another business cannot see Salon A''s appointments, hours or schedules');

reset role;
select * from finish();
rollback;
