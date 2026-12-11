-- Eventflo: Survey Management.
-- Surveys live in the 'surveys' record; responses in 'sresp-<surveyId>' records (both in ems_docs).
-- Participants never read the tables: these two functions return only the survey they were sent
-- and accept one validated response. Applied automatically by Netlify on deploy. Safe to re-run.

create or replace function public.ems_survey_find(p_pub text) returns jsonb
language sql stable set search_path = public as $$
  select x from public.ems_docs d, jsonb_array_elements(coalesce(d.data->'list', '[]'::jsonb)) x
  where d.key = 'surveys' and x->>'pub' = p_pub limit 1
$$;

create or replace function public.ems_survey_get(p_pub text, p_tok text) returns jsonb
language plpgsql stable set search_path = public as $$
declare s jsonb; ev jsonb; cl jsonb; reg jsonb; already boolean := false;
begin
  if p_pub is null or length(p_pub) < 10 then return null; end if;
  s := public.ems_survey_find(p_pub);
  if s is null then return null; end if;
  if s->>'status' = 'draft' then
    return jsonb_build_object('survey', jsonb_build_object('status', 'draft', 'name', s->>'name', 'questions', '[]'::jsonb), 'now', public.ems_now_ms());
  end if;
  if coalesce(s->>'eventId', '') <> '' then
    select data into ev from public.ems_docs where key = 'event-' || (s->>'eventId');
  end if;
  select x into cl from public.ems_docs m, jsonb_array_elements(coalesce(m.data->'clients', '[]'::jsonb)) x
    where m.key = 'meta' and x->>'id' = coalesce(nullif(s->>'companyId', ''), ev->>'clientId');
  if ev is not null and p_tok is not null and length(p_tok) >= 12 then
    select x into reg from jsonb_array_elements(coalesce(ev->'regs', '[]'::jsonb)) x where x->>'tok' = p_tok;
    if reg is not null then
      already := exists (select 1 from public.ems_docs r, jsonb_array_elements(coalesce(r.data->'rows', '[]'::jsonb)) y
                         where r.key = 'sresp-' || (s->>'id') and y->>'reg' = reg->>'id');
    end if;
  end if;
  return jsonb_build_object(
    'survey', s - 'createdBy' - 'updatedBy',
    'event', case when ev is null then null else
      jsonb_build_object('id', ev->>'id', 'name', ev->>'name', 'clientId', ev->>'clientId', 'startDate', ev->>'startDate', 'startTime', ev->>'startTime',
                         'endDate', ev->>'endDate', 'endTime', ev->>'endTime', 'tz', ev->>'tz', 'venue', ev->>'venue', 'onlineLink', ev->>'onlineLink',
                         'coord', ev->'coord', 'support', ev->>'support', 'state', ev->>'state') end,
    'client', cl,
    'media', case when ev is null then null else (select data - 'hero' from public.ems_docs where key = 'media-' || (ev->>'id')) end,
    'guest', reg is not null,
    'already', already,
    'now', public.ems_now_ms());
end $$;

create or replace function public.ems_survey_submit(p_pub text, p_tok text, p_answers jsonb, p_meta jsonb) returns jsonb
language plpgsql set search_path = public as $$
declare
  s jsonb; ev jsonb; reg jsonb; rid text; nowms bigint := public.ems_now_ms(); tz text;
  q jsonb; v jsonb; vt text; startms bigint; endms bigint; clean jsonb := '{}'::jsonb; rkey text; opts jsonb; num numeric;
begin
  if p_pub is null or length(p_pub) < 10 then return jsonb_build_object('err', 'missing'); end if;
  s := public.ems_survey_find(p_pub);
  if s is null then return jsonb_build_object('err', 'missing'); end if;
  if s->>'status' = 'draft' then return jsonb_build_object('err', 'notopen'); end if;
  if s->>'status' <> 'active' then return jsonb_build_object('err', 'closed'); end if;
  if coalesce(s->>'eventId', '') <> '' then
    select data into ev from public.ems_docs where key = 'event-' || (s->>'eventId');
  end if;
  tz := coalesce(nullif(ev->>'tz', ''), 'UTC');
  startms := public.ems_ts(nullif(s->>'startDate', ''), '00:00', tz);
  endms := public.ems_ts(nullif(s->>'endDate', ''), '23:59', tz);
  if startms is not null and nowms < startms then return jsonb_build_object('err', 'notopen'); end if;
  if endms is not null and nowms > endms + 59999 then return jsonb_build_object('err', 'closed'); end if;
  if ev is not null and p_tok is not null and length(p_tok) >= 12 then
    select x into reg from jsonb_array_elements(coalesce(ev->'regs', '[]'::jsonb)) x where x->>'tok' = p_tok;
  end if;
  if reg is null and coalesce(s->>'access', 'link') = 'guests' then return jsonb_build_object('err', 'guestonly'); end if;
  rid := reg->>'id';
  if p_answers is null or jsonb_typeof(p_answers) <> 'object' then return jsonb_build_object('err', 'invalid'); end if;

  for q in select value from jsonb_array_elements(coalesce(s->'questions', '[]'::jsonb)) loop
    v := p_answers->(q->>'id');
    if v is null or v = 'null'::jsonb or v = '""'::jsonb or v = '[]'::jsonb then
      if coalesce((q->>'required')::boolean, false) then return jsonb_build_object('err', 'required', 'q', q->>'id'); end if;
      continue;
    end if;
    vt := jsonb_typeof(v);
    opts := case when q->>'type' = 'yesno' then '["Yes","No"]'::jsonb else coalesce(q->'options', '[]'::jsonb) end;
    if q->>'type' in ('single', 'dropdown', 'yesno') then
      if vt <> 'string' or not (opts ? (v #>> '{}')) then return jsonb_build_object('err', 'invalid', 'q', q->>'id'); end if;
    elsif q->>'type' = 'multi' then
      if vt <> 'array' or exists (select 1 from jsonb_array_elements(v) a where jsonb_typeof(a) <> 'string' or not (opts ? (a #>> '{}'))) then
        return jsonb_build_object('err', 'invalid', 'q', q->>'id'); end if;
    elsif q->>'type' = 'rating' then
      if vt not in ('number', 'string') or (v #>> '{}') !~ '^-?[0-9]+$' then return jsonb_build_object('err', 'invalid', 'q', q->>'id'); end if;
      num := (v #>> '{}')::numeric;
      if num < coalesce((q->>'min')::numeric, 1) or num > coalesce((q->>'max')::numeric, 5) then return jsonb_build_object('err', 'invalid', 'q', q->>'id'); end if;
      v := to_jsonb(num::int);
    elsif q->>'type' = 'date' then
      if vt <> 'string' or (v #>> '{}') !~ '^\d{4}-\d{2}-\d{2}$' then return jsonb_build_object('err', 'invalid', 'q', q->>'id'); end if;
    else
      if vt <> 'string' then return jsonb_build_object('err', 'invalid', 'q', q->>'id'); end if;
      v := to_jsonb(left(v #>> '{}', 5000));
    end if;
    clean := clean || jsonb_build_object(q->>'id', v);
  end loop;

  rkey := 'sresp-' || (s->>'id');
  insert into public.ems_docs (key, data, version, updated_at)
    values (rkey, jsonb_build_object('surveyId', s->>'id', 'rows', '[]'::jsonb), 1, now())
    on conflict (key) do nothing;
  perform 1 from public.ems_docs where key = rkey for update;
  if rid is not null and exists (select 1 from public.ems_docs r, jsonb_array_elements(coalesce(r.data->'rows', '[]'::jsonb)) y
                                 where r.key = rkey and y->>'reg' = rid) then
    return jsonb_build_object('err', 'already');
  end if;
  update public.ems_docs
    set data = jsonb_set(data, '{rows}', coalesce(data->'rows', '[]'::jsonb) || jsonb_build_array(jsonb_build_object(
          'id', substr(md5(random()::text || clock_timestamp()::text), 1, 10), 'at', nowms,
          'v', coalesce((s->>'version')::int, 1), 'reg', coalesce(rid, ''), 'ans', clean))),
        version = version + 1, updated_at = now()
    where key = rkey;
  return jsonb_build_object('ok', true);
end $$;
