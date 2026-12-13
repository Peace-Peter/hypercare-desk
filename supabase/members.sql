-- Add the people who can sign in to Hypercare Desk.
-- Edit the rows below (emails in lowercase), then run in Supabase: SQL Editor > New query > Run.
-- Roles: 'director', 'consultant', or 'client' (client key users also need the client name).
-- Run it again any time you add someone. To remove someone: delete from public.members where email = '...';

insert into public.members (email, firm_id, role, name, client)
select m.email, f.id, m.role, m.name, m.client
from public.firms f
cross join (values
  ('your.name@acedconsulting.com',   'director',   'Your Name',      null),
  ('consultant1@acedconsulting.com', 'consultant', 'Consultant One', null),
  ('keyuser@chappal.com',            'client',     'Chappal Key User', 'Chappal')
) as m(email, role, name, client)
where f.name = 'ACED Business Solutions'
on conflict (email) do update
  set role = excluded.role, name = excluded.name, client = excluded.client, firm_id = excluded.firm_id;
