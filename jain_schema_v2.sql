-- ============================================================
-- Jain Contacts Database Schema v2
-- Based on jainsample.csv field analysis
-- Run in: Supabase Dashboard > SQL Editor > New Query
-- ============================================================

create extension if not exists "uuid-ossp";
create extension if not exists "pg_trgm";

-- Drop old table if rebuilding
-- drop table if exists jain_messages cascade;
-- drop table if exists jain_campaigns cascade;
-- drop table if exists jain_contacts cascade;

-- ============================================================
-- MAIN CONTACTS TABLE
-- ============================================================
create table if not exists jain_contacts (
  id               uuid primary key default uuid_generate_v4(),

  -- Core identity
  name             text not null,

  -- Contact channels
  mobile           text,
  email            text,
  email_contact    text,   -- secondary email column from source data

  -- Location
  address          text,
  city             text,
  pincode          text,
  state            text,

  -- Professional
  company          text,
  salary_raw       text,   -- raw string: "INR: 5.55 lacs (PA)", "Rs. 15.0 lacs"
  salary_lacs      numeric(8,2),  -- parsed numeric value in lacs
  work_experience  text,   -- raw: "5 Years 2 Months", "8 Year(s) 5 Month(s)"
  experience_months integer,  -- parsed total months for sorting/filtering
  level            text,   -- "Middle - Manager, Assistant Manager" etc

  -- Source tracking
  source_file      text,
  source_sheet     text,
  dedupe_key       text unique,

  -- Computed completeness score 0-100
  completeness     smallint generated always as (
    (case when mobile        is not null and mobile        <> '' then 20 else 0 end) +
    (case when email         is not null and email         <> '' then 25 else 0 end) +
    (case when city          is not null and city          <> '' then 15 else 0 end) +
    (case when state         is not null and state         <> '' then 10 else 0 end) +
    (case when company       is not null and company       <> '' then 15 else 0 end) +
    (case when address       is not null and address       <> '' then 10 else 0 end) +
    (case when work_experience is not null and work_experience <> '' then 5 else 0 end)
  ) stored,

  -- Boolean flags for fast filtering
  has_mobile       boolean generated always as (mobile is not null and mobile <> '') stored,
  has_email        boolean generated always as (
    (email is not null and email <> '') or
    (email_contact is not null and email_contact <> '')
  ) stored,
  has_company      boolean generated always as (company is not null and company <> '') stored,
  is_professional  boolean generated always as (
    company is not null and company <> '' and
    work_experience is not null and work_experience <> ''
  ) stored,
  is_senior        boolean generated always as (
    level like '%Senior%' or level like '%Manager%' or
    level like '%Director%' or level like '%Head%' or
    level like '%VP%' or level like '%President%'
  ) stored,

  -- Campaign tracking
  last_contacted_at timestamptz,
  contact_count     integer default 0,
  do_not_contact    boolean default false,

  created_at       timestamptz default now(),
  updated_at       timestamptz default now()
);

-- ============================================================
-- INDEXES for fast search and filter
-- ============================================================
create index if not exists idx_jc_name_trgm    on jain_contacts using gin(name gin_trgm_ops);
create index if not exists idx_jc_company_trgm on jain_contacts using gin(company gin_trgm_ops);
create index if not exists idx_jc_city_trgm    on jain_contacts using gin(city gin_trgm_ops);
create index if not exists idx_jc_email        on jain_contacts (lower(email));
create index if not exists idx_jc_mobile       on jain_contacts (mobile);
create index if not exists idx_jc_state        on jain_contacts (state);
create index if not exists idx_jc_city         on jain_contacts (city);
create index if not exists idx_jc_has_email    on jain_contacts (has_email);
create index if not exists idx_jc_has_mobile   on jain_contacts (has_mobile);
create index if not exists idx_jc_has_company  on jain_contacts (has_company);
create index if not exists idx_jc_professional on jain_contacts (is_professional);
create index if not exists idx_jc_senior       on jain_contacts (is_senior);
create index if not exists idx_jc_completeness on jain_contacts (completeness desc);
create index if not exists idx_jc_salary_lacs  on jain_contacts (salary_lacs desc nulls last);
create index if not exists idx_jc_exp_months   on jain_contacts (experience_months desc nulls last);
create index if not exists idx_jc_source       on jain_contacts (source_file);
create index if not exists idx_jc_dnc          on jain_contacts (do_not_contact);

-- ============================================================
-- CAMPAIGNS TABLE
-- ============================================================
create table if not exists jain_campaigns (
  id              uuid primary key default uuid_generate_v4(),
  name            text not null,
  description     text,
  status          text default 'draft'
                    check (status in ('draft','active','paused','completed','archived')),
  channel         text check (channel in ('email','whatsapp','sms','multi')),
  segment_id      text,
  ai_prompt       text,
  message_template text,
  daily_limit     integer default 50,
  tone            text default 'warm',
  total_contacts  integer default 0,
  sent_count      integer default 0,
  reply_count     integer default 0,
  meeting_count   integer default 0,
  starts_at       timestamptz,
  completed_at    timestamptz,
  created_at      timestamptz default now(),
  updated_at      timestamptz default now()
);

-- ============================================================
-- MESSAGES TABLE
-- ============================================================
create table if not exists jain_messages (
  id            uuid primary key default uuid_generate_v4(),
  campaign_id   uuid references jain_campaigns(id) on delete cascade,
  contact_id    uuid references jain_contacts(id) on delete cascade,
  channel       text not null check (channel in ('email','whatsapp','sms')),
  subject       text,
  body          text,
  status        text default 'pending'
                  check (status in ('pending','queued','sent','delivered','opened','replied','bounced','failed','unsubscribed')),
  ai_model      text,
  sent_at       timestamptz,
  delivered_at  timestamptz,
  opened_at     timestamptz,
  replied_at    timestamptz,
  reply_body    text,
  error_msg     text,
  created_at    timestamptz default now(),
  unique(campaign_id, contact_id, channel)
);

create index if not exists idx_jm_campaign   on jain_messages (campaign_id);
create index if not exists idx_jm_contact    on jain_messages (contact_id);
create index if not exists idx_jm_status     on jain_messages (status);
create index if not exists idx_jm_channel    on jain_messages (channel);
create index if not exists idx_jm_replied    on jain_messages (replied_at) where replied_at is not null;

-- ============================================================
-- VIEWS
-- ============================================================

-- High quality: email + mobile + city
create or replace view vw_jain_best as
select * from jain_contacts
where has_email and has_mobile and city is not null and do_not_contact = false
order by completeness desc;

-- Email ready
create or replace view vw_jain_email_ready as
select id,name,email,email_contact,mobile,city,state,company,
       work_experience,salary_raw,salary_lacs,level,completeness
from jain_contacts
where has_email and do_not_contact = false
order by completeness desc;

-- WhatsApp / mobile ready
create or replace view vw_jain_whatsapp_ready as
select id,name,mobile,email,city,state,company,completeness
from jain_contacts
where has_mobile and do_not_contact = false
order by completeness desc;

-- Professionals (have company + experience)
create or replace view vw_jain_professionals as
select id,name,email,mobile,company,salary_raw,salary_lacs,
       work_experience,experience_months,level,city,state,completeness
from jain_contacts
where is_professional and do_not_contact = false
order by salary_lacs desc nulls last, experience_months desc nulls last;

-- Senior professionals
create or replace view vw_jain_senior as
select id,name,email,mobile,company,salary_raw,salary_lacs,
       work_experience,level,city,state,completeness
from jain_contacts
where is_senior and has_email and do_not_contact = false
order by salary_lacs desc nulls last;

-- High earners (salary_lacs >= 10)
create or replace view vw_jain_high_earners as
select id,name,email,mobile,company,salary_raw,salary_lacs,
       work_experience,level,city,state
from jain_contacts
where salary_lacs >= 10 and has_email and do_not_contact = false
order by salary_lacs desc;

-- Dashboard stats
create or replace view vw_jain_stats as
select
  count(*)                                                    as total,
  count(*) filter (where has_email)                           as with_email,
  count(*) filter (where has_mobile)                          as with_mobile,
  count(*) filter (where has_email and has_mobile)            as with_both,
  count(*) filter (where is_professional)                     as professionals,
  count(*) filter (where is_senior)                           as senior,
  count(*) filter (where salary_lacs >= 10)                   as high_earners,
  count(*) filter (where do_not_contact)                      as do_not_contact,
  round(avg(completeness),1)                                  as avg_completeness,
  count(distinct lower(trim(city)))                           as unique_cities,
  count(distinct upper(trim(state)))                          as unique_states
from jain_contacts;

-- City breakdown
create or replace view vw_jain_by_city as
select
  lower(trim(city))                                   as city_norm,
  max(city)                                           as city,
  max(state)                                          as state,
  count(*)                                            as total,
  count(*) filter (where has_email)                   as with_email,
  count(*) filter (where has_mobile)                  as with_mobile,
  count(*) filter (where is_professional)             as professionals,
  round(avg(completeness),0)                          as avg_score
from jain_contacts
where city is not null and city <> ''
group by lower(trim(city))
order by total desc;

-- Campaign performance summary
create or replace view vw_jain_campaign_stats as
select
  c.id, c.name, c.status, c.channel, c.segment_id,
  c.daily_limit, c.created_at,
  count(m.id)                                           as total_messages,
  count(*) filter (where m.status = 'sent')             as sent,
  count(*) filter (where m.status = 'delivered')        as delivered,
  count(*) filter (where m.status = 'opened')           as opened,
  count(*) filter (where m.status = 'replied')          as replied,
  count(*) filter (where m.status = 'bounced')          as bounced,
  count(*) filter (where m.status = 'failed')           as failed,
  round(100.0 * count(*) filter (where m.status='replied')
        / nullif(count(*) filter (where m.status in ('sent','delivered','opened')),0), 1) as reply_rate_pct
from jain_campaigns c
left join jain_messages m on m.campaign_id = c.id
group by c.id, c.name, c.status, c.channel, c.segment_id,
         c.daily_limit, c.created_at
order by c.created_at desc;

-- ============================================================
-- ROW LEVEL SECURITY
-- ============================================================
alter table jain_contacts  enable row level security;
alter table jain_campaigns enable row level security;
alter table jain_messages  enable row level security;

drop policy if exists "service_all" on jain_contacts;
drop policy if exists "service_all" on jain_campaigns;
drop policy if exists "service_all" on jain_messages;

create policy "service_all" on jain_contacts  for all using (true);
create policy "service_all" on jain_campaigns for all using (true);
create policy "service_all" on jain_messages  for all using (true);

-- ============================================================
-- HELPER FUNCTION: parse salary to lacs
-- Run manually after import to populate salary_lacs
-- UPDATE jain_contacts SET salary_lacs = parse_salary_to_lacs(salary_raw);
-- ============================================================
create or replace function parse_salary_to_lacs(raw text)
returns numeric(8,2) language plpgsql as $$
declare
  cleaned text;
  val numeric;
begin
  if raw is null or raw = '' then return null; end if;
  cleaned := regexp_replace(lower(raw), '[^0-9.]', ' ', 'g');
  cleaned := trim(regexp_replace(cleaned, '\s+', ' ', 'g'));
  begin
    val := split_part(cleaned, ' ', 1)::numeric;
    return val;
  exception when others then
    return null;
  end;
end;
$$;

-- ============================================================
-- HELPER FUNCTION: parse experience to total months
-- UPDATE jain_contacts SET experience_months = parse_experience_months(work_experience);
-- ============================================================
create or replace function parse_experience_months(raw text)
returns integer language plpgsql as $$
declare
  years  integer := 0;
  months integer := 0;
  m      text[];
begin
  if raw is null or raw = '' then return null; end if;
  m := regexp_match(lower(raw), '(\d+)\s*year');
  if m is not null then years := m[1]::integer; end if;
  m := regexp_match(lower(raw), '(\d+)\s*month');
  if m is not null then months := m[1]::integer; end if;
  return (years * 12) + months;
end;
$$;
