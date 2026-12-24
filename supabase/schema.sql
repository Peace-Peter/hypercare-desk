-- Hypercare Desk: database setup
-- Run once in Supabase: SQL Editor > New query > paste this whole file > Run.

-- ---------- Tables ----------

create table public.firms (
  id uuid primary key default gen_random_uuid(),
  name text not null,
  clients text[] not null default '{}',
  sla jsonb not null default '{"High":24,"Medium":72,"Low":120}',  -- hours to resolve
  created_at timestamptz not null default now()
);

-- Who can sign in, and what they see. Add people here (see members.sql).
create table public.members (
  email text primary key check (email = lower(email)),
  firm_id uuid not null references public.firms(id) on delete cascade,
  role text not null check (role in ('consultant', 'director', 'client', 'viewer')),
  client text,                                  -- required for client key users
  name text,
  created_at timestamptz not null default now(),
  check (role <> 'client' or client is not null)
);

create table public.tickets (
  id uuid primary key default gen_random_uuid(),
  firm_id uuid not null references public.firms(id) on delete cascade,
  code text,                                    -- set automatically, e.g. FI-0001
  title text not null,
  description text,
  client text not null,
  module text not null check (module in ('DEV','BASIS','FINANCE','MM','EAM','SD','PS','SFC','DATA','OCM')),
  priority text not null check (priority in ('High', 'Medium', 'Low')),
  status text not null default 'New' check (status in ('New', 'In progress', 'Awaiting client', 'Resolved', 'Closed')),
  assignee text,
  tcode text,
  raised_by text,
  created_at timestamptz not null default now(),
  resolved_at timestamptz,
  unique (firm_id, code)
);
create index tickets_firm_idx on public.tickets (firm_id, created_at);

create table public.ticket_notes (
  id bigint generated always as identity primary key,
  ticket_id uuid not null references public.tickets(id) on delete cascade,
  firm_id uuid not null references public.firms(id) on delete cascade,
  author text not null,
  author_email text not null default lower(auth.jwt() ->> 'email'),
  body text not null,
  created_at timestamptz not null default now()
);
create index ticket_notes_ticket_idx on public.ticket_notes (ticket_id, created_at);

-- Running number per firm and module, used for ticket IDs.
create table public.code_counters (
  firm_id uuid not null references public.firms(id) on delete cascade,
  prefix text not null,
  last int not null default 0,
  primary key (firm_id, prefix)
);

-- ---------- Who is signed in ----------

create or replace function public.my_firm() returns uuid
language sql stable security definer set search_path = public as $$
  select firm_id from public.members where email = lower(auth.jwt() ->> 'email')
$$;

create or replace function public.my_role() returns text
language sql stable security definer set search_path = public as $$
  select role from public.members where email = lower(auth.jwt() ->> 'email')
$$;

create or replace function public.my_client() returns text
language sql stable security definer set search_path = public as $$
  select client from public.members where email = lower(auth.jwt() ->> 'email')
$$;

-- ---------- Ticket IDs and resolution time ----------
-- New ticket, or module changed: give it the next ID for that module (FI-0001, MM-0001 ...).
-- Status moves to Resolved/Closed: record when. Reopened: clear it.

create or replace function public.tickets_before_write() returns trigger
language plpgsql security definer set search_path = public as $$
declare
  p text;
  n int;
begin
  if tg_op = 'INSERT' or new.module is distinct from old.module then
    p := case when new.module = 'FINANCE' then 'FI' else new.module end;
    insert into public.code_counters as c (firm_id, prefix, last)
      values (new.firm_id, p, 1)
      on conflict (firm_id, prefix) do update set last = c.last + 1
      returning last into n;
    new.code := p || '-' || lpad(n::text, 4, '0');
  end if;

  if new.status in ('Resolved', 'Closed') then
    if tg_op = 'INSERT' or old.status not in ('Resolved', 'Closed') then
      new.resolved_at := now();
    end if;
  else
    new.resolved_at := null;
  end if;

  if tg_op = 'UPDATE' then
    new.created_at := old.created_at;
    new.firm_id := old.firm_id;
  end if;
  return new;
end $$;

create trigger tickets_before_write
  before insert or update on public.tickets
  for each row execute function public.tickets_before_write();

-- ---------- Access rules ----------

alter table public.firms enable row level security;
alter table public.members enable row level security;
alter table public.tickets enable row level security;
alter table public.ticket_notes enable row level security;
alter table public.code_counters enable row level security;  -- no policies: only the trigger uses it

create policy "Members read their own firm" on public.firms
  for select to authenticated using (id = public.my_firm());

create policy "Directors update firm settings" on public.firms
  for update to authenticated
  using (id = public.my_firm() and public.my_role() = 'director')
  with check (id = public.my_firm());

create policy "People read their own membership" on public.members
  for select to authenticated using (email = lower(auth.jwt() ->> 'email'));

-- Staff see all their firm's tickets. Client key users see only their company's.
create policy "Read tickets" on public.tickets
  for select to authenticated
  using (firm_id = public.my_firm() and (public.my_role() <> 'client' or client = public.my_client()));

create policy "Staff log tickets" on public.tickets
  for insert to authenticated
  with check (firm_id = public.my_firm() and public.my_role() in ('consultant', 'director'));

create policy "Clients raise requests" on public.tickets
  for insert to authenticated
  with check (firm_id = public.my_firm() and public.my_role() = 'client'
              and client = public.my_client() and status = 'New');

create policy "Staff update tickets" on public.tickets
  for update to authenticated
  using (firm_id = public.my_firm() and public.my_role() in ('consultant', 'director'))
  with check (firm_id = public.my_firm());

-- No delete policy: tickets cannot be deleted from the app.

create policy "Read notes on visible tickets" on public.ticket_notes
  for select to authenticated
  using (ticket_id in (select id from public.tickets));

create policy "Post notes on visible tickets" on public.ticket_notes
  for insert to authenticated
  with check (firm_id = public.my_firm() and public.my_role() <> 'viewer'
              and ticket_id in (select id from public.tickets)
              and author_email = lower(auth.jwt() ->> 'email'));

-- ---------- Table permissions for the app ----------
-- Works whether or not "Grant API access to new tables automatically" was ticked.
-- The access rules above still decide which rows each person can see or change.
grant usage on schema public to anon, authenticated;
grant select, update on public.firms to authenticated;
grant select on public.members to authenticated;
grant select, insert, update on public.tickets to authenticated;
grant select, insert on public.ticket_notes to authenticated;
revoke execute on function public.my_firm(), public.my_role(), public.my_client() from public, anon;
grant execute on function public.my_firm(), public.my_role(), public.my_client() to authenticated;
revoke execute on function public.tickets_before_write() from public, anon, authenticated;

-- ---------- Live updates ----------
alter publication supabase_realtime add table public.tickets, public.ticket_notes;

-- ---------- ACED workspace ----------
insert into public.firms (name, clients)
values ('ACED Business Solutions', array['Chappal', 'Geoplex', 'Gilmor', 'Craneburg', 'Hamilton']);

-- ---------------------------------------------------------------
-- Ticket IDs handed out before acknowledgement + email import
-- ---------------------------------------------------------------
create table if not exists public.reserved_codes (
  firm_id uuid not null references public.firms(id) on delete cascade,
  code text not null,
  module text not null,
  reserved_by text not null default lower(auth.jwt()->>'email'),
  reserved_at timestamptz not null default now(),
  used_at timestamptz,
  primary key (firm_id, code)
);
alter table public.reserved_codes enable row level security;
create policy "Staff read reserved IDs" on public.reserved_codes for select to authenticated
  using (firm_id = public.my_firm() and public.my_role() in ('consultant','director'));
create policy "Staff cancel reserved IDs" on public.reserved_codes for delete to authenticated
  using (firm_id = public.my_firm() and public.my_role() in ('consultant','director') and used_at is null);
grant select, delete on public.reserved_codes to authenticated;

create table if not exists public.imported_emails (
  firm_id uuid not null references public.firms(id) on delete cascade,
  key text not null,
  code text,
  imported_at timestamptz not null default now(),
  primary key (firm_id, key)
);
alter table public.imported_emails enable row level security;
create policy "Staff read imported emails" on public.imported_emails for select to authenticated
  using (firm_id = public.my_firm() and public.my_role() in ('consultant','director'));
create policy "Staff log imported emails" on public.imported_emails for insert to authenticated
  with check (firm_id = public.my_firm() and public.my_role() in ('consultant','director'));
grant select, insert on public.imported_emails to authenticated;

alter table public.firms add column if not exists domains jsonb not null default '{}'::jsonb;

create or replace function public.reserve_code(p_module text)
returns text language plpgsql security definer set search_path = public as $$
declare p text; n int; f uuid := public.my_firm(); c text;
begin
  if public.my_role() not in ('consultant','director') then raise exception 'Not allowed'; end if;
  if p_module not in ('DEV','BASIS','FINANCE','MM','EAM','SD','PS','SFC','DATA','OCM') then raise exception 'Unknown module %', p_module; end if;
  p := case when p_module = 'FINANCE' then 'FI' else p_module end;
  insert into public.code_counters as cc (firm_id, prefix, last) values (f, p, 1)
    on conflict (firm_id, prefix) do update set last = cc.last + 1 returning last into n;
  c := p || '-' || lpad(n::text, 4, '0');
  insert into public.reserved_codes (firm_id, code, module) values (f, c, p_module);
  return c;
end $$;
revoke execute on function public.reserve_code(text) from public, anon;
grant execute on function public.reserve_code(text) to authenticated;

-- tickets_before_write (replaces the version above): keeps a reserved ID on insert
create or replace function public.tickets_before_write()
returns trigger language plpgsql security definer set search_path = public as $function$
declare p text; n int;
begin
  if tg_op = 'INSERT' and new.code is not null and exists (
       select 1 from public.reserved_codes r
       where r.firm_id = new.firm_id and r.code = new.code and r.module = new.module and r.used_at is null) then
    update public.reserved_codes set used_at = now() where firm_id = new.firm_id and code = new.code;
  elsif tg_op = 'INSERT' or new.module is distinct from old.module then
    p := case when new.module = 'FINANCE' then 'FI' else new.module end;
    insert into public.code_counters as c (firm_id, prefix, last) values (new.firm_id, p, 1)
      on conflict (firm_id, prefix) do update set last = c.last + 1 returning last into n;
    new.code := p || '-' || lpad(n::text, 4, '0');
  end if;
  if new.status in ('Resolved', 'Closed') then
    if tg_op = 'INSERT' or old.status not in ('Resolved', 'Closed') then new.resolved_at := now(); end if;
  else
    new.resolved_at := null;
  end if;
  if tg_op = 'UPDATE' then new.created_at := old.created_at; new.firm_id := old.firm_id; end if;
  return new;
end $function$;

-- ---------------------------------------------------------------
-- Implementation activities (IDs like FI-IMP-0001)
-- ---------------------------------------------------------------
create table if not exists public.activities (
  id uuid primary key default gen_random_uuid(),
  firm_id uuid not null references public.firms(id) on delete cascade,
  code text,
  title text not null,
  description text,
  project text not null,
  module text not null check (module in ('DEV','BASIS','FINANCE','MM','EAM','SD','PS','SFC','DATA','OCM')),
  priority text not null default 'Medium' check (priority in ('High','Medium','Low')),
  status text not null default 'Not started' check (status in ('Not started','In progress','Blocked','Completed')),
  assignee text,
  blocker text,
  created_at timestamptz not null default now(),
  completed_at timestamptz,
  unique (firm_id, code)
);
create table if not exists public.activity_notes (
  id uuid primary key default gen_random_uuid(),
  activity_id uuid not null references public.activities(id) on delete cascade,
  firm_id uuid not null references public.firms(id) on delete cascade,
  author text,
  author_email text,
  body text not null,
  created_at timestamptz not null default now()
);
create index if not exists activity_notes_activity on public.activity_notes(activity_id);

create or replace function public.activities_before_write()
returns trigger language plpgsql security definer set search_path = public as $$
declare p text; n int;
begin
  if tg_op = 'INSERT' or new.module is distinct from old.module then
    p := (case when new.module = 'FINANCE' then 'FI' else new.module end) || '-IMP';
    insert into public.code_counters as c (firm_id, prefix, last) values (new.firm_id, p, 1)
      on conflict (firm_id, prefix) do update set last = c.last + 1 returning last into n;
    new.code := p || '-' || lpad(n::text, 4, '0');
  end if;
  if new.status = 'Completed' then
    if tg_op = 'INSERT' or old.status <> 'Completed' then new.completed_at := now(); end if;
  else
    new.completed_at := null;
  end if;
  if tg_op = 'UPDATE' then new.created_at := old.created_at; new.firm_id := old.firm_id; end if;
  return new;
end $$;
revoke execute on function public.activities_before_write() from public, anon, authenticated;
create trigger activities_before_write before insert or update on public.activities
  for each row execute function public.activities_before_write();

alter table public.activities enable row level security;
alter table public.activity_notes enable row level security;
create policy "Staff and viewers read activities" on public.activities for select to authenticated
  using (firm_id = public.my_firm() and public.my_role() in ('consultant','director','viewer'));
create policy "Staff add activities" on public.activities for insert to authenticated
  with check (firm_id = public.my_firm() and public.my_role() in ('consultant','director'));
create policy "Staff update activities" on public.activities for update to authenticated
  using (firm_id = public.my_firm() and public.my_role() in ('consultant','director'))
  with check (firm_id = public.my_firm());
create policy "Read activity notes" on public.activity_notes for select to authenticated
  using (activity_id in (select id from public.activities));
create policy "Staff post activity notes" on public.activity_notes for insert to authenticated
  with check (firm_id = public.my_firm() and public.my_role() in ('consultant','director')
    and activity_id in (select id from public.activities)
    and author_email = lower(auth.jwt()->>'email'));
grant select, insert, update on public.activities to authenticated;
grant select, insert on public.activity_notes to authenticated;
alter publication supabase_realtime add table public.activities, public.activity_notes;

-- ---------------------------------------------------------------
-- Excel import: keep IDs and dates that come from the Excel sheets
-- (replaces the trigger functions above)
-- ---------------------------------------------------------------
create or replace function public.bump_counter(f uuid, c text)
returns void language plpgsql security definer set search_path = public as $$
declare p text; n int;
begin
  if c !~ '-[0-9]+$' then return; end if;
  p := regexp_replace(c, '-[0-9]+$', '');
  n := (regexp_match(c, '-([0-9]+)$'))[1]::int;
  insert into public.code_counters as cc (firm_id, prefix, last) values (f, p, n)
    on conflict (firm_id, prefix) do update set last = greatest(cc.last, excluded.last);
end $$;
revoke execute on function public.bump_counter(uuid, text) from public, anon, authenticated;

create or replace function public.tickets_before_write()
returns trigger language plpgsql security definer set search_path = public as $function$
declare p text; n int;
begin
  if tg_op = 'INSERT' and new.code is not null then
    new.code := upper(trim(new.code));
    update public.reserved_codes set used_at = now() where firm_id = new.firm_id and code = new.code and used_at is null;
    perform public.bump_counter(new.firm_id, new.code);
  elsif tg_op = 'INSERT' or (new.module is distinct from old.module and new.code is not distinct from old.code) then
    p := case when new.module = 'FINANCE' then 'FI' else new.module end;
    insert into public.code_counters as c (firm_id, prefix, last) values (new.firm_id, p, 1)
      on conflict (firm_id, prefix) do update set last = c.last + 1 returning last into n;
    new.code := p || '-' || lpad(n::text, 4, '0');
  end if;
  if new.status in ('Resolved', 'Closed') then
    if tg_op = 'INSERT' then new.resolved_at := coalesce(new.resolved_at, now());
    elsif old.status not in ('Resolved', 'Closed') then
      new.resolved_at := case when new.resolved_at is distinct from old.resolved_at and new.resolved_at is not null then new.resolved_at else now() end;
    else new.resolved_at := coalesce(new.resolved_at, old.resolved_at, now());
    end if;
  else
    new.resolved_at := null;
  end if;
  if tg_op = 'UPDATE' then new.firm_id := old.firm_id; end if;
  return new;
end $function$;

create or replace function public.activities_before_write()
returns trigger language plpgsql security definer set search_path = public as $$
declare p text; n int;
begin
  if tg_op = 'INSERT' and new.code is not null then
    new.code := upper(trim(new.code));
    perform public.bump_counter(new.firm_id, new.code);
  elsif tg_op = 'INSERT' or (new.module is distinct from old.module and new.code is not distinct from old.code) then
    p := (case when new.module = 'FINANCE' then 'FI' else new.module end) || '-IMP';
    insert into public.code_counters as c (firm_id, prefix, last) values (new.firm_id, p, 1)
      on conflict (firm_id, prefix) do update set last = c.last + 1 returning last into n;
    new.code := p || '-' || lpad(n::text, 4, '0');
  end if;
  if new.status = 'Completed' then
    if tg_op = 'INSERT' then new.completed_at := coalesce(new.completed_at, now());
    elsif old.status <> 'Completed' then
      new.completed_at := case when new.completed_at is distinct from old.completed_at and new.completed_at is not null then new.completed_at else now() end;
    else new.completed_at := coalesce(new.completed_at, old.completed_at, now());
    end if;
  else
    new.completed_at := null;
  end if;
  if tg_op = 'UPDATE' then new.firm_id := old.firm_id; end if;
  return new;
end $$;

-- ---------------------------------------------------------------
-- Attendance tracker (director only)
-- ---------------------------------------------------------------
create table if not exists public.consultants (
  id uuid primary key default gen_random_uuid(),
  firm_id uuid not null references public.firms(id) on delete cascade,
  name text not null,
  module text,
  active boolean not null default true,
  created_at timestamptz not null default now()
);
create table if not exists public.attendance (
  firm_id uuid not null references public.firms(id) on delete cascade,
  consultant_id uuid not null references public.consultants(id) on delete cascade,
  meeting_date date not null,
  status text not null check (status in ('present','excused','absent')),
  reason text,
  report_updated boolean,
  marked_by text default lower(auth.jwt()->>'email'),
  updated_at timestamptz not null default now(),
  primary key (consultant_id, meeting_date)
);
alter table public.consultants enable row level security;
alter table public.attendance enable row level security;
create policy "Director manages consultants" on public.consultants for all to authenticated
  using (firm_id = public.my_firm() and public.my_role() = 'director')
  with check (firm_id = public.my_firm() and public.my_role() = 'director');
create policy "Director manages attendance" on public.attendance for all to authenticated
  using (firm_id = public.my_firm() and public.my_role() = 'director')
  with check (firm_id = public.my_firm() and public.my_role() = 'director'
    and consultant_id in (select id from public.consultants));
grant select, insert, update, delete on public.consultants, public.attendance to authenticated;
