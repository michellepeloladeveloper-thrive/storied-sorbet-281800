-- Eventflo 11 Dec 2026 update
-- 1. Guest-triggered confirmations/receipts are recorded as 'queued' (not 'delivered'); the app sends them through the
--    email provider and records the real outcome. Rows created earlier keep their existing status.
-- 2. Public registrations get the category 'Uncategorised' instead of assuming 'Customer'.
-- 3. Guest pages receive the Event Support (admin) contact from Administration settings.
-- Only functions are replaced. No tables or data are changed.

create or replace function public.ems_guest_get(p_tok text) returns jsonb
language plpgsql stable set search_path = public as $$
declare d record; r jsonb; c jsonb; cl jsonb;
begin
  if p_tok is null or length(p_tok) < 12 then return null; end if;
  select key, data into d from public.ems_docs
    where key like 'event-%' and data->'regs' @> jsonb_build_array(jsonb_build_object('tok', p_tok)) limit 1;
  if not found then return null; end if;
  select x - 'note' into r from jsonb_array_elements(d.data->'regs') x where x->>'tok' = p_tok;
  select x - 'notes' - 'tags' into c from public.ems_docs cd, jsonb_array_elements(cd.data->'list') x
    where cd.key = 'contacts-' || (d.data->>'clientId') and x->>'id' = r->>'cid';
  select x into cl from public.ems_docs m, jsonb_array_elements(m.data->'clients') x
    where m.key = 'meta' and x->>'id' = d.data->>'clientId';
  return jsonb_build_object(
    'event', (d.data - 'regs' - 'activity' - 'campaigns' - 'scheduledSends' - 'stateLog' - 'owner' - 'team')
             || jsonb_build_object('regs', jsonb_build_array(r), '_usage', public.ems_usage(d.data, r->>'id', public.ems_now_ms()))
             || jsonb_build_object('_support', (select m2.data->'settings'->'adminContact' from public.ems_docs m2 where m2.key = 'meta')),
    'contact', c, 'client', cl, 'media', (select data from public.ems_docs where key = 'media-' || (d.data->>'id')));
end $$;

create or replace function public.ems_public_get(p_event text) returns jsonb
language plpgsql stable set search_path = public as $$
declare ev jsonb; cl jsonb;
begin
  select data into ev from public.ems_docs where key = 'event-' || p_event;
  if ev is null or not coalesce((ev->>'publicReg')::boolean, false) then return null; end if;
  select x into cl from public.ems_docs m, jsonb_array_elements(m.data->'clients') x where m.key = 'meta' and x->>'id' = ev->>'clientId';
  return jsonb_build_object(
    'event', (ev - 'regs' - 'activity' - 'campaigns' - 'scheduledSends' - 'stateLog' - 'owner' - 'team')
             || jsonb_build_object('regs', '[]'::jsonb, '_usage', public.ems_usage(ev, null, public.ems_now_ms()))
             || jsonb_build_object('_support', (select m2.data->'settings'->'adminContact' from public.ems_docs m2 where m2.key = 'meta')),
    'contact', null, 'client', cl, 'media', (select data from public.ems_docs where key = 'media-' || p_event));
end $$;

create or replace function public.ems_respond_core(p_key text, p_rid text, p_resp jsonb, p_by text) returns jsonb
language plpgsql set search_path = public as $$
declare
  ev jsonb; idx int; r jsonb; nowms bigint := public.ems_now_ms();
  st text; want text; status text; tz text; startms bigint; regclose bigint; cutoff bigint; regopen bigint;
  allowance int; plus jsonb := '[]'; newplus jsonb := '[]'; need int; cap int; u jsonb; s jsonb; sid text; scap int;
  fromst text; offer_active boolean; what text; i int; ckey text; cdoc jsonb; cidx int; ctype text; sup boolean;
begin
  select data into ev from public.ems_docs where key = p_key for update;
  if ev is null then return jsonb_build_object('err', 'missing'); end if;
  select (o - 1)::int, x into idx, r from jsonb_array_elements(ev->'regs') with ordinality t(x, o) where x->>'id' = p_rid;
  if r is null then return jsonb_build_object('err', 'missing'); end if;

  st := ev->>'state'; want := p_resp->>'rsvp'; tz := coalesce(nullif(ev->>'tz', ''), 'UTC');
  startms := public.ems_ts(ev->>'startDate', ev->>'startTime', tz);
  regclose := coalesce(public.ems_ts(ev->>'regCloseDate', coalesce(nullif(ev->>'regCloseTime', ''), '23:59'), tz), startms);
  cutoff := coalesce(public.ems_ts(ev->>'cutoffDate', coalesce(nullif(ev->>'cutoffTime', ''), '23:59'), tz), regclose);
  regopen := public.ems_ts(ev->>'regOpenDate', coalesce(nullif(ev->>'regOpenTime', ''), '00:00'), tz);
  fromst := r->>'rsvp';
  offer_active := fromst = 'waitlisted' and coalesce((r->'offer'->>'exp')::bigint, 0) > nowms;

  if want is null or want not in ('accepted', 'declined', 'cancelled') then return jsonb_build_object('err', 'invalid'); end if;
  if st = 'Draft' then return jsonb_build_object('err', 'notopen'); end if;
  if st in ('Cancelled', 'Archived', 'Completed') then return jsonb_build_object('err', 'closed'); end if;
  if st = 'Registration closed' and want not in ('declined', 'cancelled') then return jsonb_build_object('err', 'regclosed'); end if;
  if fromst <> 'none' and nowms > cutoff then return jsonb_build_object('err', 'cutoff'); end if;
  if fromst = 'none' and nowms > regclose and not offer_active then return jsonb_build_object('err', 'regclosed'); end if;
  if regopen is not null and nowms < regopen and r->>'src' <> 'invite' then return jsonb_build_object('err', 'notopen'); end if;

  status := want;
  if want = 'accepted' then
    allowance := coalesce(nullif(ev->>'allowance', '')::int, 0);
    select coalesce(jsonb_agg(x order by o), '[]') into plus
      from jsonb_array_elements(coalesce(p_resp->'plus', '[]')) with ordinality t(x, o) where o <= allowance;
    need := 1 + jsonb_array_length(plus);
    u := public.ems_usage(ev, p_rid, nowms);
    cap := coalesce(nullif(ev->>'capacity', '')::int, 0);
    if cap > 0 and (u->>'used')::int + (u->>'held')::int + need > cap then
      if coalesce((ev->>'waitlist')::boolean, false) then status := 'waitlisted';
      else return jsonb_build_object('err', 'full'); end if;
    end if;
    if status = 'accepted' then
      for sid in select jsonb_array_elements_text(coalesce(p_resp->'sess', '[]')) loop
        select x into s from jsonb_array_elements(coalesce(ev->'sessions', '[]')) x where x->>'id' = sid;
        scap := coalesce(nullif(s->>'capacity', '')::int, 0);
        if s is not null and scap > 0 and coalesce((u->'sess'->>sid)::int, 0) + need > scap then
          return jsonb_build_object('err', 'session_full', 'session', s->>'name');
        end if;
      end loop;
    end if;
    for i in 0 .. jsonb_array_length(plus) - 1 loop
      newplus := newplus || jsonb_build_array(jsonb_build_object(
        'id', coalesce(r->'plus'->i->>'id', 'g' || substr(md5(random()::text), 1, 8)),
        'name', plus->i->>'name', 'dietary', coalesce(plus->i->>'dietary', 'None'),
        'ci', coalesce((r->'plus'->i->>'ci')::boolean, false)));
    end loop;
    r := r || jsonb_build_object('sess', coalesce(p_resp->'sess', '[]'), 'plus', newplus);
  end if;

  if jsonb_typeof(p_resp->'ans') = 'object' then r := jsonb_set(r, '{ans}', coalesce(r->'ans', '{}') || (p_resp->'ans')); end if;
  what := case when status = 'waitlisted' then 'Joined the waitlist (event full)'
               when fromst = status then 'Updated details'
               when fromst = 'none' then public.ems_label(status)
               else 'Changed from ' || public.ems_label(fromst) || ' to ' || public.ems_label(status) end;
  r := r || jsonb_build_object('rsvp', status, 'resp', nowms, 'offer', null,
         'hist', coalesce(r->'hist', '[]') || jsonb_build_array(jsonb_build_object('ts', nowms, 'by', p_by,
           'a', what || case when offer_active and status = 'accepted' then ' (accepted waitlist offer)' else '' end)));
  ev := jsonb_set(ev, array['regs', idx::text], r);
  if fromst <> status then
    ev := jsonb_set(ev, '{activity}', (select coalesce(jsonb_agg(x order by o), '[]') from jsonb_array_elements(
            jsonb_build_array(jsonb_build_object('ts', nowms, 'by', p_by, 'text', 'Guest response: ' || what, 'type', 'rsvp'))
            || coalesce(ev->'activity', '[]')) with ordinality t(x, o) where o <= 400));
  end if;
  update public.ems_docs set data = ev, version = version + 1, updated_at = now() where key = p_key;

  -- Contact details the guest confirmed (email is never changed from a guest link)
  ckey := 'contacts-' || (ev->>'clientId');
  if jsonb_typeof(p_resp->'contact') = 'object' then
    select data into cdoc from public.ems_docs where key = ckey for update;
    select (o - 1)::int into cidx from jsonb_array_elements(cdoc->'list') with ordinality t(x, o) where x->>'id' = r->>'cid';
    if cidx is not null then
      cdoc := jsonb_set(cdoc, array['list', cidx::text], (cdoc->'list'->cidx) || (select coalesce(jsonb_object_agg(k, v), '{}')
                from jsonb_each(p_resp->'contact') e(k, v)
                where k in ('title', 'first', 'last', 'mobile', 'org', 'job', 'dept', 'marketing') and v <> '""'::jsonb));
      update public.ems_docs set data = cdoc, version = version + 1, updated_at = now() where key = ckey;
    end if;
  end if;

  -- Automatic confirmation or receipt: queued here; an open staff view sends it through the email provider
  ctype := case when status = 'accepted' and (fromst <> 'accepted' or coalesce((p_resp->>'notifyUpdate')::boolean, false)) then 'confirmation'
                when status in ('declined', 'cancelled') and fromst <> status then 'decline_receipt' end;
  if ctype is not null and coalesce((ev->'comms'->ctype->>'enabled')::boolean, true) then
    select coalesce((x->>'suppressed')::boolean, false) into sup from public.ems_docs d, jsonb_array_elements(d.data->'list') x
      where d.key = ckey and x->>'id' = r->>'cid';
    update public.ems_docs set data = jsonb_set(data, '{rows}', coalesce(data->'rows', '[]') || jsonb_build_array(jsonb_build_object(
        'i', substr(md5(random()::text), 1, 7), 'r', p_rid, 't', ctype, 's', case when sup then 'suppressed' else 'queued' end,
        'a', 1, 'ts', nowms, 'c', 'auto-' || p_rid || '-' || nowms, 'v', coalesce((ev->'templates'->ctype->>'v')::int, 1),
        'trg', 'auto', 'by', 'System'))),
      version = version + 1, updated_at = now()
      where key = 'deliv-' || (ev->>'id');
  end if;
  return jsonb_build_object('ok', true, 'status', status, 'from', fromst);
end $$;

create or replace function public.ems_public_register(p_event text, p_vals jsonb, p_resp jsonb) returns jsonb
language plpgsql set search_path = public as $$
declare ev jsonb; ckey text; cdoc jsonb; em text; cid text; rid text; tok text; ex jsonb; res jsonb; nowms bigint := public.ems_now_ms();
begin
  select data into ev from public.ems_docs where key = 'event-' || p_event;
  if ev is null or not coalesce((ev->>'publicReg')::boolean, false) then return jsonb_build_object('err', 'closed'); end if;
  em := lower(trim(coalesce(p_vals->>'email', '')));
  if em !~ '^[^@\s,;]+@[^@\s,;]+\.[a-z]{2,}$' or coalesce(p_vals->>'first', '') = '' or coalesce(p_vals->>'last', '') = '' then
    return jsonb_build_object('err', 'invalid'); end if;
  ckey := 'contacts-' || (ev->>'clientId');
  select data into cdoc from public.ems_docs where key = ckey for update;
  select x->>'id' into cid from jsonb_array_elements(cdoc->'list') x where lower(x->>'email') = em;
  if cid is not null then
    select x into ex from public.ems_docs d, jsonb_array_elements(d.data->'regs') x where d.key = 'event-' || p_event and x->>'cid' = cid;
    if ex is not null then return jsonb_build_object('err', 'already'); end if;
  else
    cid := 'p' || substr(md5(random()::text), 1, 7);
    cdoc := jsonb_set(cdoc, '{list}', coalesce(cdoc->'list', '[]') || jsonb_build_array(jsonb_build_object(
      'id', cid, 'title', coalesce(p_vals->>'title', ''), 'first', left(p_vals->>'first', 120), 'last', left(p_vals->>'last', 120), 'email', em,
      'mobile', left(coalesce(p_vals->>'mobile', ''), 40), 'org', left(coalesce(p_vals->>'org', ''), 200), 'job', left(coalesce(p_vals->>'job', ''), 200),
      'dept', left(coalesce(p_vals->>'dept', ''), 200), 'category', 'Uncategorised', 'tags', jsonb_build_array('Public registration'),
      'notes', '', 'marketing', coalesce((p_vals->>'marketing')::boolean, false), 'suppressed', false, 'createdAt', nowms)));
    update public.ems_docs set data = cdoc, version = version + 1, updated_at = now() where key = ckey;
  end if;
  rid := 'r' || substr(md5(random()::text), 1, 7); tok := replace(gen_random_uuid()::text, '-', '');
  update public.ems_docs set data = jsonb_set(data, '{regs}', coalesce(data->'regs', '[]') || jsonb_build_array(jsonb_build_object(
      'id', rid, 'cid', cid, 'tok', tok, 'cat', 'Uncategorised', 'src', 'public', 'inv', 'not_sent', 'rsvp', 'none',
      'sess', '[]'::jsonb, 'plus', '[]'::jsonb, 'ans', '{}'::jsonb,
      'hist', jsonb_build_array(jsonb_build_object('ts', nowms, 'by', 'Guest', 'a', 'Registered via public link')),
      'ci', false, 'ciAt', null, 'sci', '{}'::jsonb, 'offer', null, 'note', '', 'resp', null))),
    version = version + 1, updated_at = now()
    where key = 'event-' || p_event;
  res := public.ems_respond_core('event-' || p_event, rid, coalesce(p_resp, '{}') || jsonb_build_object('rsvp', 'accepted'), 'Guest');
  if res ? 'err' then
    update public.ems_docs set data = jsonb_set(data, '{regs}', (select coalesce(jsonb_agg(x order by o), '[]')
        from jsonb_array_elements(data->'regs') with ordinality t(x, o) where x->>'id' <> rid)),
      version = version + 1, updated_at = now() where key = 'event-' || p_event;
    return res;
  end if;
  return res || jsonb_build_object('tok', tok);
end $$;
