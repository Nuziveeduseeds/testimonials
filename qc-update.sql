-- NSL Farmer Testimonials — Quality check update (run once in Supabase → SQL Editor → New query → Run).
-- Safe to run more than once. Existing videos and settings are kept.

alter table public.videos add column if not exists video_type text;
alter table public.videos add column if not exists source text;
alter table public.videos add column if not exists auto_qc_score real;     -- phone score (without content relevance)
alter table public.videos add column if not exists auto_qc_status text;    -- approved / review (re-record videos are never uploaded)
alter table public.videos add column if not exists auto_qc jsonb;          -- parameter scores, issues, technical details
alter table public.videos add column if not exists content_score real;     -- content relevance 1–5, set by an admin
alter table public.videos add column if not exists final_qc_score real;    -- weighted score incl. content relevance
alter table public.videos add column if not exists qc_class text;          -- Excellent / Good / Average / Poor / Very Poor
create index if not exists videos_auto_qc_idx on public.videos (auto_qc_status);

create or replace function public.submit_video(p_mdo text, p jsonb)
returns json
language plpgsql
security definer
set search_path = public
as $$
declare
  m public.mdos%rowtype;
  q_score real := least(5, greatest(1, nullif(p->>'auto_qc_score', '')::real));
  q_status text := case when p->>'auto_qc_status' in ('approved', 'review') then p->>'auto_qc_status' else null end;
begin
  select * into m from public.mdos where mdo_id = p_mdo and active;
  if not found then
    raise exception 'MDO % is not active', p_mdo;
  end if;
  if coalesce(p->>'id', '') !~ '^[A-Za-z0-9-]{8,64}$' then
    raise exception 'bad video id';
  end if;
  insert into public.videos (
    id, mdo_id, mdo_name, state, district, crop, product_id, variety, product_code, language, orientation,
    farmer_name, farmer_village, farmer_taluka, farmer_district, farmer_state, farmer_phone,
    has_ticker, duration, size, mime, path, thumb_path, recorded_at,
    video_type, source, auto_qc_score, auto_qc_status, auto_qc, final_qc_score, qc_class)
  values (
    p->>'id', m.mdo_id, m.name, coalesce(nullif(p->>'state', ''), m.state), m.district,
    p->>'crop', nullif(p->>'product_id', '')::integer, p->>'variety', p->>'product_code', p->>'language', p->>'orientation',
    p->>'farmer_name', p->>'farmer_village', p->>'farmer_taluka', p->>'farmer_district', p->>'farmer_state', p->>'farmer_phone',
    coalesce((p->>'has_ticker')::boolean, false), nullif(p->>'duration', '')::real, nullif(p->>'size', '')::bigint, p->>'mime',
    p->>'path', p->>'thumb_path', coalesce(nullif(p->>'recorded_at', '')::timestamptz, now()),
    left(p->>'video_type', 30), left(p->>'source', 10), q_score, q_status,
    case when jsonb_typeof(p->'auto_qc') = 'object' and length((p->'auto_qc')::text) < 20000 then p->'auto_qc' else null end,
    q_score, left(p->>'qc_class', 20))
  on conflict (id) do nothing;
  return json_build_object('ok', true);
end;
$$;

revoke all on function public.submit_video(text, jsonb) from public;
grant execute on function public.submit_video(text, jsonb) to anon, authenticated;

-- ---------- re-record count (QC failures on the phone; the video itself is never kept) ----------
create table if not exists public.qc_rejects (
  id text primary key,
  mdo_id text not null references public.mdos (mdo_id),
  mdo_name text, state text, district text,
  video_type text, source text, score real, reasons text[], crop text, language text, duration real,
  recorded_at timestamptz, received_at timestamptz not null default now()
);
create index if not exists qc_rejects_mdo_idx on public.qc_rejects (mdo_id);
create index if not exists qc_rejects_time_idx on public.qc_rejects (recorded_at desc);
alter table public.qc_rejects enable row level security;
grant select, delete on public.qc_rejects to authenticated;
drop policy if exists "re-record log readable by admins" on public.qc_rejects;
create policy "re-record log readable by admins" on public.qc_rejects for select to authenticated using (true);
drop policy if exists "re-record log cleared by admins" on public.qc_rejects;
create policy "re-record log cleared by admins" on public.qc_rejects for delete to authenticated using (true);

create or replace function public.log_qc_rejects(p_mdo text, p jsonb)
returns json
language plpgsql
security definer
set search_path = public
as $$
declare
  m public.mdos%rowtype;
  r jsonb;
  n integer := 0;
begin
  select * into m from public.mdos where mdo_id = p_mdo and active;
  if not found then
    raise exception 'MDO % is not active', p_mdo;
  end if;
  if jsonb_typeof(p) <> 'array' or jsonb_array_length(p) > 500 then
    raise exception 'bad request';
  end if;
  for r in select * from jsonb_array_elements(p) loop
    if coalesce(r->>'id', '') ~ '^[A-Za-z0-9-]{8,64}$' then
      insert into public.qc_rejects (id, mdo_id, mdo_name, state, district, video_type, source, score, reasons, crop, language, duration, recorded_at)
      values (r->>'id', m.mdo_id, m.name, coalesce(nullif(r->>'state', ''), m.state), m.district, left(r->>'video_type', 30), left(r->>'source', 10),
        least(5, greatest(1, nullif(r->>'score', '')::real)),
        (select array_agg(left(x, 160)) from (select jsonb_array_elements_text(case when jsonb_typeof(r->'reasons') = 'array' then r->'reasons' else '[]'::jsonb end) x limit 6) t),
        left(r->>'crop', 40), left(r->>'language', 20), nullif(r->>'duration', '')::real, coalesce(nullif(r->>'recorded_at', '')::timestamptz, now()))
      on conflict (id) do nothing;
      n := n + 1;
    end if;
  end loop;
  return json_build_object('ok', true, 'n', n);
end;
$$;
revoke all on function public.log_qc_rejects(text, jsonb) from public;
grant execute on function public.log_qc_rejects(text, jsonb) to anon, authenticated;
