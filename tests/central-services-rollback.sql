-- Self-contained transactional test. Every schema/data change is rolled back.
BEGIN;
-- Additive services: existing participant rows and answers remain untouched.
CREATE TABLE IF NOT EXISTS nasamat_private.central_draws (
  day date PRIMARY KEY, qid text NOT NULL, result jsonb NOT NULL,
  created_at timestamptz NOT NULL DEFAULT '2048-01-01 20:01:00Z'::timestamptz
);
CREATE TABLE IF NOT EXISTS nasamat_private.prizes (
  draw_day date NOT NULL REFERENCES nasamat_private.central_draws(day),
  winner_pid text NOT NULL, title text NOT NULL DEFAULT '',
  delivered boolean NOT NULL DEFAULT false, note text NOT NULL DEFAULT '',
  updated_at timestamptz NOT NULL DEFAULT '2048-01-01 20:01:00Z'::timestamptz, updated_by text NOT NULL,
  PRIMARY KEY(draw_day,winner_pid)
);
CREATE TABLE IF NOT EXISTS nasamat_private.support_requests (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(), ticket_hash text NOT NULL,
  category text NOT NULL, message text NOT NULL, status text NOT NULL DEFAULT 'open',
  reply text NOT NULL DEFAULT '', created_at timestamptz NOT NULL DEFAULT '2048-01-01 20:01:00Z'::timestamptz,
  updated_at timestamptz NOT NULL DEFAULT '2048-01-01 20:01:00Z'::timestamptz
);
CREATE TABLE IF NOT EXISTS nasamat_private.backup_snapshots (
  id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  created_at timestamptz NOT NULL DEFAULT '2048-01-01 20:01:00Z'::timestamptz, payload jsonb NOT NULL
);
ALTER TABLE nasamat_private.central_draws ENABLE ROW LEVEL SECURITY;
ALTER TABLE nasamat_private.prizes ENABLE ROW LEVEL SECURITY;
ALTER TABLE nasamat_private.support_requests ENABLE ROW LEVEL SECURITY;
ALTER TABLE nasamat_private.backup_snapshots ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON nasamat_private.central_draws,nasamat_private.prizes,nasamat_private.support_requests,nasamat_private.backup_snapshots FROM PUBLIC,anon,authenticated;

CREATE OR REPLACE FUNCTION nasamat_private.require_role(p_tok text,p_roles text[])
RETURNS text LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE v_role text;
BEGIN
 SELECT s.role INTO v_role FROM nasamat_private.supervisor_sessions s
 WHERE s.token_hash=nasamat_private.sess_hash(p_tok) AND s.exp>'2048-01-01 20:01:00Z'::timestamptz AND length(p_tok)>=24;
 IF v_role IS NULL OR NOT (v_role='super' OR v_role=ANY(p_roles)) THEN
   RAISE EXCEPTION 'supervisor permission denied' USING ERRCODE='42501';
 END IF;
 RETURN v_role;
END $$;
REVOKE ALL ON FUNCTION nasamat_private.require_role(text,text[]) FROM PUBLIC,anon,authenticated;

CREATE OR REPLACE FUNCTION nasamat_private.question_raw(q jsonb)
RETURNS text LANGUAGE sql IMMUTABLE SET search_path='' AS $$
 SELECT coalesce(nullif(q->>'raw',''),concat_ws(E'\n',nullif(q->>'ref',''),nullif(q->>'text',''),
 (SELECT string_agg((ARRAY['أ','ب','ج','د','هـ','و'])[i::int]||'- '||v,E'\n' ORDER BY i)
  FROM jsonb_array_elements_text(coalesce(q->'opts','[]')) WITH ORDINALITY x(v,i))))
$$;
CREATE OR REPLACE FUNCTION nasamat_private.digest_mod(p_hex text,p_n integer)
RETURNS integer LANGUAGE plpgsql IMMUTABLE STRICT SET search_path='' AS $$
DECLARE v integer:=0; i integer; b bytea:=decode(p_hex,'hex');
BEGIN
 IF p_n<1 THEN RAISE EXCEPTION 'empty list'; END IF;
 FOR i IN 0..length(b)-1 LOOP v:=((v::bigint*256+get_byte(b,i))%p_n)::int; END LOOP;
 RETURN v;
END $$;
REVOKE ALL ON FUNCTION nasamat_private.question_raw(jsonb),nasamat_private.digest_mod(text,integer) FROM PUBLIC,anon,authenticated;

CREATE OR REPLACE FUNCTION nasamat_private.central_draw_tick()
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE loc timestamp:='2048-01-01 20:01:00Z'::timestamptz AT TIME ZONE 'Asia/Riyadh'; d date:=loc::date;
 st jsonb; q jsonb; qs jsonb; candidates jsonb; pool text[]; ids text[]; winners text[]:='{}';
 names jsonb:='[]'; seed text; lh text; result jsonb; idx integer; j integer; n integer;
BEGIN
 PERFORM pg_advisory_xact_lock(hashtext('nasamat-central-draw'),hashtext(d::text));
 SELECT v INTO st FROM nasamat_private.shared WHERE k='settings';
 IF st IS NULL THEN RETURN jsonb_build_object('status','awaiting_settings'); END IF;
 IF loc::time<coalesce(nullif(st->>'drawAt','')::time,'23:00'::time) THEN RETURN jsonb_build_object('status','not_due'); END IF;
 IF EXISTS(SELECT 1 FROM nasamat_private.central_draws WHERE day=d) THEN RETURN jsonb_build_object('status','already_drawn'); END IF;
 SELECT v INTO qs FROM nasamat_private.shared WHERE k='questions';
 SELECT x INTO q FROM jsonb_array_elements(coalesce(qs,'[]')) x
 WHERE x->>'date'=d::text AND x->>'type'='mcq'
 ORDER BY (x->>'id'=st->>'activeQ') DESC NULLS LAST,x->>'id' LIMIT 1;
 IF q IS NULL THEN RETURN jsonb_build_object('status','no_published_question'); END IF;
 IF coalesce(q->>'correct','') NOT IN ('أ','ب','ج','د','هـ','و') THEN RETURN jsonb_build_object('status','invalid_answer_key'); END IF;
 SELECT coalesce(jsonb_agg(jsonb_build_object('pid',pid,'name',name) ORDER BY pid),'[]') INTO candidates FROM (
 SELECT DISTINCT ON (pid) left(encode(sha256(convert_to(c.salt||nasamat_private.norm_mobile(e.mobile_number),'UTF8')),'hex'),16) pid,
 btrim(e.participant_name) name
 FROM nasamat_private.entries e CROSS JOIN nasamat_private.config c
 WHERE c.id=1 AND e.day=d::text AND e.question_text=nasamat_private.question_raw(q)
 AND e.choice=q->>'correct'
 AND e.created_at >= ((d+coalesce(nullif(st->>'open','')::time,'05:00'::time)) AT TIME ZONE 'Asia/Riyadh')
 AND e.created_at < ((d+coalesce(nullif(st->>'close','')::time,'20:00'::time)+interval '2 minutes') AT TIME ZONE 'Asia/Riyadh')
 AND (NOT coalesce((st->>'excludePrev')::boolean,false) OR NOT EXISTS (
 SELECT 1 FROM nasamat_private.central_draws prev
 WHERE prev.result->'wp' ? left(encode(sha256(convert_to(c.salt||nasamat_private.norm_mobile(e.mobile_number),'UTF8')),'hex'),16)))
 ORDER BY pid,e.created_at,e.participant_id) eligible;
 SELECT array_agg(x->>'pid' ORDER BY x->>'pid') INTO ids FROM jsonb_array_elements(candidates) x;
 n:=coalesce(array_length(ids,1),0);
 IF n=0 THEN RETURN jsonb_build_object('status','no_eligible_entries'); END IF;
 pool:=ids; seed:=encode(extensions.gen_random_bytes(32),'hex');
 lh:=encode(sha256(convert_to(array_to_string(ids,'|'),'UTF8')),'hex');
 FOR j IN 0..least(greatest(coalesce((st->>'perDraw')::int,1),1),20,n)-1 LOOP
 idx:=1+nasamat_private.digest_mod(encode(sha256(convert_to(seed||':'||j,'UTF8')),'hex'),array_length(pool,1));
 winners:=array_append(winners,pool[idx]);
 names:=names||jsonb_build_array((SELECT x->>'name' FROM jsonb_array_elements(candidates) x WHERE x->>'pid'=pool[idx]));
 pool:=array_remove(pool,pool[idx]);
 END LOOP;
 result:=jsonb_build_object('id','central-'||d,'auto',1,'central',true,'kind','daily','qid',q->>'id','date',d,
 'title','قرعة الساعة ١١ — '||d,'at',floor(extract(epoch FROM '2048-01-01 20:01:00Z'::timestamptz)*1000),'n',n,'seed',seed,'hash',lh,
 'list',to_jsonb(ids),'w',names,'wp',to_jsonb(winners),'algorithm','sha256-seed-index-v1');
 INSERT INTO nasamat_private.central_draws(day,qid,result) VALUES(d,q->>'id',result);
 RETURN jsonb_build_object('status','drawn','id',result->>'id','count',n);
END $$;
REVOKE ALL ON FUNCTION nasamat_private.central_draw_tick() FROM PUBLIC,anon,authenticated;

CREATE OR REPLACE FUNCTION public.nasamat_central_results()
RETURNS jsonb LANGUAGE sql STABLE SECURITY DEFINER SET search_path='' AS $$
 SELECT coalesce(jsonb_agg(result ORDER BY day),'[]') FROM nasamat_private.central_draws
$$;
REVOKE ALL ON FUNCTION public.nasamat_central_results() FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.nasamat_central_results() TO anon,authenticated;

CREATE OR REPLACE FUNCTION public.nasamat_control_status(p_tok text)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE out jsonb;
BEGIN
 PERFORM nasamat_private.require_role(p_tok,ARRAY['q','rep','prize']);
 SELECT jsonb_build_object('at','2048-01-01 20:01:00Z'::timestamptz,'participants',(SELECT count(*) FROM public.participants),
 'answers',(SELECT coalesce(sum(jsonb_array_length(answers)),0) FROM public.participants),
 'today_answers',(SELECT count(*) FROM nasamat_private.answer_times WHERE day=('2048-01-01 20:01:00Z'::timestamptz AT TIME ZONE 'Asia/Riyadh')::date::text),
 'questions',(SELECT jsonb_array_length(v) FROM nasamat_private.shared WHERE k='questions'),
 'settings_ready',EXISTS(SELECT 1 FROM nasamat_private.shared WHERE k='settings'),
 'draws',(SELECT count(*) FROM nasamat_private.central_draws),
 'last_backup',(SELECT max(created_at) FROM nasamat_private.backup_snapshots),
 'support_open',(SELECT count(*) FROM nasamat_private.support_requests WHERE status='open'),
 'prizes',coalesce((SELECT jsonb_agg(to_jsonb(p)) FROM nasamat_private.prizes p),'[]')) INTO out;
 RETURN out;
END $$;
REVOKE ALL ON FUNCTION public.nasamat_control_status(text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.nasamat_control_status(text) TO anon,authenticated;

CREATE OR REPLACE FUNCTION public.nasamat_prize_save(p_tok text,p_day date,p_pid text,p_title text,p_delivered boolean,p_note text)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
BEGIN
 PERFORM nasamat_private.require_role(p_tok,ARRAY['prize']);
 IF length(p_title)>150 OR length(p_note)>1000 OR NOT EXISTS(SELECT 1 FROM nasamat_private.central_draws WHERE day=p_day AND result->'wp' ? p_pid) THEN
 RAISE EXCEPTION 'invalid prize'; END IF;
 INSERT INTO nasamat_private.prizes(draw_day,winner_pid,title,delivered,note,updated_by)
 VALUES(p_day,p_pid,coalesce(p_title,''),coalesce(p_delivered,false),coalesce(p_note,''),nasamat_private.sess_hash(p_tok))
 ON CONFLICT(draw_day,winner_pid) DO UPDATE SET title=excluded.title,delivered=excluded.delivered,note=excluded.note,updated_at='2048-01-01 20:01:00Z'::timestamptz,updated_by=excluded.updated_by;
END $$;
REVOKE ALL ON FUNCTION public.nasamat_prize_save(text,date,text,text,boolean,text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.nasamat_prize_save(text,date,text,text,boolean,text) TO anon,authenticated;

CREATE OR REPLACE FUNCTION nasamat_private.snapshot_backup()
RETURNS bigint LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE bid bigint;
BEGIN
 INSERT INTO nasamat_private.backup_snapshots(payload) SELECT jsonb_build_object('version',1,
 'participants',(SELECT coalesce(jsonb_agg(to_jsonb(p)),'[]') FROM public.participants p),
 'shared',(SELECT coalesce(jsonb_agg(to_jsonb(s)),'[]') FROM nasamat_private.shared s),
 'answer_times',(SELECT coalesce(jsonb_agg(to_jsonb(t)),'[]') FROM nasamat_private.answer_times t),
 'draws',(SELECT coalesce(jsonb_agg(to_jsonb(d)),'[]') FROM nasamat_private.central_draws d),
 'prizes',(SELECT coalesce(jsonb_agg(to_jsonb(p)),'[]') FROM nasamat_private.prizes p)) RETURNING id INTO bid;
 -- Keep all existing snapshots; retention is an explicit operational decision.
 RETURN bid;
END $$;
REVOKE ALL ON FUNCTION nasamat_private.snapshot_backup() FROM PUBLIC,anon,authenticated;

CREATE OR REPLACE FUNCTION public.nasamat_support(p_ticket uuid,p_category text,p_message text)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE h text:=encode(sha256(convert_to(p_ticket::text,'UTF8')),'hex'); rid uuid;
BEGIN
 IF NOT EXISTS(SELECT 1 FROM public.participants WHERE submission_key_hash=h) THEN RAISE EXCEPTION 'registration required'; END IF;
 IF p_category NOT IN ('login','registration','answers','other') OR length(trim(p_message)) NOT BETWEEN 5 AND 1500 THEN RAISE EXCEPTION 'invalid request'; END IF;
 PERFORM pg_advisory_xact_lock(hashtext('nasamat-support'),hashtext(h));
 IF (SELECT count(*) FROM nasamat_private.support_requests WHERE ticket_hash=h AND created_at>'2048-01-01 20:01:00Z'::timestamptz-interval '1 day')>=3 THEN RAISE EXCEPTION 'rate limited'; END IF;
 INSERT INTO nasamat_private.support_requests(ticket_hash,category,message) VALUES(h,p_category,trim(p_message)) RETURNING id INTO rid;
 RETURN rid;
END $$;
CREATE OR REPLACE FUNCTION public.nasamat_support_admin(p_tok text,p_id uuid DEFAULT NULL,p_reply text DEFAULT NULL,p_status text DEFAULT NULL)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
BEGIN
 PERFORM nasamat_private.require_role(p_tok,ARRAY[]::text[]);
 IF p_id IS NOT NULL THEN
 IF p_status NOT IN ('open','resolved') OR length(p_reply)>1500 THEN RAISE EXCEPTION 'invalid reply'; END IF;
 UPDATE nasamat_private.support_requests SET reply=coalesce(p_reply,''),status=p_status,updated_at='2048-01-01 20:01:00Z'::timestamptz WHERE id=p_id;
 END IF;
 RETURN coalesce((SELECT jsonb_agg(x) FROM (SELECT id,category,message,status,reply,created_at FROM nasamat_private.support_requests ORDER BY created_at DESC LIMIT 100) x),'[]');
END $$;
REVOKE ALL ON FUNCTION public.nasamat_support(uuid,text,text),public.nasamat_support_admin(text,uuid,text,text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.nasamat_support(uuid,text,text),public.nasamat_support_admin(text,uuid,text,text) TO anon,authenticated;

CREATE TABLE IF NOT EXISTS nasamat_private.ticket_aliases (
 ticket_hash text PRIMARY KEY, participant_id bigint NOT NULL REFERENCES public.participants(id),
 user_id uuid NOT NULL REFERENCES auth.users(id), created_at timestamptz NOT NULL DEFAULT '2048-01-01 20:01:00Z'::timestamptz
);
ALTER TABLE nasamat_private.ticket_aliases ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON nasamat_private.ticket_aliases FROM PUBLIC,anon,authenticated;
CREATE OR REPLACE FUNCTION public.nasamat_verified_account(p_ticket uuid,p_name text DEFAULT NULL,p_city text DEFAULT NULL)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE uid uuid:=auth.uid(); phone text; pid bigint; h text; rowdata public.participants; all_answers jsonb;
BEGIN
 IF uid IS NULL OR p_ticket IS NULL THEN RAISE EXCEPTION 'verified phone required' USING ERRCODE='42501'; END IF;
 SELECT nasamat_private.norm_mobile(u.phone) INTO phone FROM auth.users u WHERE u.id=uid AND u.phone_confirmed_at IS NOT NULL;
 IF phone IS NULL OR phone !~ '^5[0-9]{8}$' THEN RAISE EXCEPTION 'verified phone required' USING ERRCODE='42501'; END IF;
 h:=encode(sha256(convert_to(p_ticket::text,'UTF8')),'hex');
 PERFORM pg_advisory_xact_lock(hashtext('nasamat-account'),hashtext(phone));
 IF EXISTS(SELECT 1 FROM public.participants WHERE submission_key_hash=h AND nasamat_private.norm_mobile(mobile)<>phone)
 OR EXISTS(SELECT 1 FROM nasamat_private.ticket_aliases WHERE ticket_hash=h AND user_id<>uid) THEN RAISE EXCEPTION 'invalid ticket'; END IF;
 SELECT p.id INTO pid FROM public.participants p WHERE nasamat_private.norm_mobile(p.mobile)=phone ORDER BY p.created_at,p.id LIMIT 1;
 IF pid IS NULL THEN
 IF coalesce(length(trim(p_name)),0) NOT BETWEEN 5 AND 150 OR coalesce(length(trim(p_city)),0) NOT BETWEEN 1 AND 120 THEN RAISE EXCEPTION 'profile required'; END IF;
 INSERT INTO public.participants(name,mobile,city,answers,submission_key_hash) VALUES(trim(p_name),'0'||phone,trim(p_city),'[]',h) RETURNING id INTO pid;
 END IF;
 INSERT INTO nasamat_private.ticket_aliases(ticket_hash,participant_id,user_id) VALUES(h,pid,uid) ON CONFLICT(ticket_hash) DO NOTHING;
 SELECT * INTO rowdata FROM public.participants WHERE id=pid;
 SELECT coalesce(jsonb_agg(a.e ORDER BY a.e->>'day'),'[]') INTO all_answers FROM public.participants p CROSS JOIN LATERAL jsonb_array_elements(p.answers) a(e) WHERE nasamat_private.norm_mobile(p.mobile)=phone;
 RETURN jsonb_build_object('name',rowdata.name,'mobile',rowdata.mobile,'city',rowdata.city,'answers',all_answers,'reg',floor(extract(epoch FROM rowdata.created_at)*1000));
END $$;
REVOKE ALL ON FUNCTION public.nasamat_verified_account(uuid,text,text) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.nasamat_verified_account(uuid,text,text) TO authenticated;

CREATE OR REPLACE FUNCTION public.nasamat_support_mine(p_ticket uuid)
RETURNS jsonb LANGUAGE sql STABLE SECURITY DEFINER SET search_path='' AS $$
 SELECT coalesce(jsonb_agg(jsonb_build_object('id',id,'category',category,'message',message,'status',status,'reply',reply,'at',created_at) ORDER BY created_at DESC),'[]')
 FROM nasamat_private.support_requests WHERE ticket_hash=encode(sha256(convert_to(p_ticket::text,'UTF8')),'hex')
$$;
REVOKE ALL ON FUNCTION public.nasamat_support_mine(uuid) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.nasamat_support_mine(uuid) TO anon,authenticated;

CREATE OR REPLACE FUNCTION nasamat_private.save_entry(ticket uuid, participant_name text, mobile_number text, city_name text, question_text text, choice text)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  loc timestamp := '2048-01-01 20:01:00Z'::timestamptz at time zone 'Asia/Riyadh';
  day_key text := ('2048-01-01 20:01:00Z'::timestamptz at time zone 'Asia/Riyadh')::date::text;
  key_hash text := encode(sha256(convert_to(ticket::text,'UTF8')),'hex');
  entry_id bigint; prior_answers jsonb; saved_answer jsonb;
  digits text; nm text; st jsonb; v_ip text; v_existing public.participants; v_question jsonb;
begin
  if ticket is null or length(trim(participant_name)) not between 1 and 150 or participant_name is null
    or mobile_number is null or length(trim(mobile_number)) not between 1 and 40
    or city_name is null or length(trim(city_name)) not between 1 and 120 then raise exception 'invalid registration'; end if;
  if (question_text is null) <> (choice is null) or length(question_text)>3000 or choice not in ('أ','ب','ج') then raise exception 'invalid answer'; end if;
  -- صيغة الجوال السعودي
  digits := regexp_replace(translate(mobile_number, '٠١٢٣٤٥٦٧٨٩۰۱۲۳۴۵۶۷۸۹', '01234567890123456789'), '\D', '', 'g');
  if digits !~ '^(05[0-9]{8}|5[0-9]{8}|9665[0-9]{8}|009665[0-9]{8})$' or right(digits, 8) ~ '^(\d)\1{7}$' then raise exception 'invalid mobile'; end if;
  nm := nasamat_private.norm_mobile(mobile_number);
  SELECT p.* INTO v_existing FROM public.participants p
  WHERE p.submission_key_hash=key_hash OR p.id=(SELECT a.participant_id FROM nasamat_private.ticket_aliases a WHERE a.ticket_hash=key_hash)
  ORDER BY p.id LIMIT 1;
  IF v_existing.id IS NOT NULL THEN
    IF nasamat_private.norm_mobile(v_existing.mobile)<>nm OR btrim(v_existing.name)<>btrim(participant_name) THEN RAISE EXCEPTION 'invalid account identity'; END IF;
    key_hash := v_existing.submission_key_hash;
  END IF;
  PERFORM pg_advisory_xact_lock(hashtext('nasamat-entry'),hashtext(nm));
  IF choice IS NOT NULL AND EXISTS(SELECT 1 FROM nasamat_private.shared WHERE k='questions') THEN
    SELECT q INTO v_question FROM nasamat_private.shared sh CROSS JOIN LATERAL jsonb_array_elements(sh.v) q
    WHERE sh.k='questions' AND q->>'date'=day_key AND nasamat_private.question_raw(q)=question_text LIMIT 1;
    IF v_question IS NULL OR coalesce((v_question->>'revealed')::boolean,false) THEN RAISE EXCEPTION 'question closed'; END IF;
  END IF;
  if not exists (select 1 from public.participants p where p.submission_key_hash = key_hash) then
    -- تذكرة جديدة: حد ٣ تذاكر لكل رقم، و٦٠ تسجيلًا في الساعة لكل عنوان
    if (select count(*) from public.participants p where nasamat_private.norm_mobile(p.mobile) = nm) >= 3 then raise exception 'too many registrations'; end if;
    v_ip := coalesce(nullif(btrim(split_part(current_setting('request.headers', true)::json->>'x-forwarded-for', ',', 1)), ''), 'local');
    delete from nasamat_private.reg_log r where r.at < '2048-01-01 20:01:00Z'::timestamptz - interval '1 day';
    if (select count(*) from nasamat_private.reg_log r where r.ip = v_ip and r.at > '2048-01-01 20:01:00Z'::timestamptz - interval '1 hour') >= 60 then raise exception 'rate limited'; end if;
    insert into nasamat_private.reg_log(ip) values (v_ip);
  end if;
  -- نافذة وقت الإجابة (حسب إعدادات الإدارة المنشورة)
  if choice is not null then
    select v into st from nasamat_private.shared where k = 'settings';
    if st is not null and coalesce((st->>'enforce')::boolean, true) then
      if loc::time < coalesce(nullif(st->>'open','')::time, time '05:00')
         or loc::time >= coalesce(nullif(st->>'close','')::time, time '20:00') + interval '2 minutes' then
        raise exception 'question closed';
      end if;
    end if;
  end if;
  insert into public.participants(name,mobile,city,answers,submission_key_hash)
  values(trim(participant_name),trim(mobile_number),trim(city_name),'[]',key_hash)
  on conflict(submission_key_hash) do update set name=excluded.name,mobile=excluded.mobile,city=excluded.city
  returning id,answers into entry_id,prior_answers;
  if choice is not null then
    select item into saved_answer from jsonb_array_elements(prior_answers) item where item->>'day'=day_key limit 1;
    if saved_answer is null then
      update public.participants set answers=prior_answers || jsonb_build_array(jsonb_build_object('day',day_key,'q',question_text,'a',choice)) where id=entry_id;
    elsif saved_answer->>'a' is distinct from choice or saved_answer->>'q' is distinct from question_text then
      raise exception 'already answered today';
    end if;
  end if;
end $function$
;
DO $tests$
DECLARE a bigint; b bigint; c bigint; q jsonb:='{"id":"__test__","date":"2048-01-01","type":"mcq","text":"TEST QUESTION","opts":["A","B","C"],"correct":"ب"}';
 out jsonb; again jsonb; tok text; ticket uuid:=gen_random_uuid(); n bigint;
BEGIN
 INSERT INTO nasamat_private.shared(k,v) VALUES('settings','{"open":"05:00","close":"20:00","drawAt":"23:00","perDraw":1,"excludePrev":true}'),('questions',jsonb_build_array(q))
 ON CONFLICT(k) DO UPDATE SET v=excluded.v;
 INSERT INTO public.participants(name,mobile,city,submission_key_hash,answers,created_at) VALUES
 ('اختبار أول','0590000101','اختبار',encode(sha256(convert_to(ticket::text,'UTF8')),'hex'),jsonb_build_array(jsonb_build_object('day','2048-01-01','q',nasamat_private.question_raw(q),'a','ب')),'2048-01-01 09:00Z') RETURNING id INTO a;
 INSERT INTO public.participants(name,mobile,city,submission_key_hash,answers,created_at) VALUES
 ('اختبار ثان','0590000102','اختبار',encode(sha256(convert_to(gen_random_uuid()::text,'UTF8')),'hex'),jsonb_build_array(jsonb_build_object('day','2048-01-01','q',nasamat_private.question_raw(q),'a','أ')),'2048-01-01 09:00Z') RETURNING id INTO b;
 INSERT INTO public.participants(name,mobile,city,submission_key_hash,answers,created_at) VALUES
 ('اختبار مزور','0590000103','اختبار',encode(sha256(convert_to(gen_random_uuid()::text,'UTF8')),'hex'),jsonb_build_array(jsonb_build_object('day','2048-01-01','q','DIFFERENT QUESTION','a','ب')),'2048-01-01 09:00Z') RETURNING id INTO c;
 UPDATE nasamat_private.answer_times SET at='2048-01-01 09:00Z' WHERE participant_id IN(a,b,c);
 out:=nasamat_private.central_draw_tick();
 IF out->>'status'<>'drawn' OR (out->>'count')::int<>1 THEN RAISE EXCEPTION 'eligibility failed: %',out; END IF;
 again:=nasamat_private.central_draw_tick();
 IF again->>'status'<>'already_drawn' THEN RAISE EXCEPTION 'idempotency failed'; END IF;
 out:=public.nasamat_central_results()->0;
 IF out->'w'->>0<>'اختبار أول' OR jsonb_array_length(out->'wp')<>1 THEN RAISE EXCEPTION 'wrong winner'; END IF;
 IF has_function_privilege('anon','nasamat_private.central_draw_tick()','execute') THEN RAISE EXCEPTION 'draw permission leak'; END IF;
 IF has_function_privilege('anon','public.nasamat_verified_account(uuid,text,text)','execute') THEN RAISE EXCEPTION 'account permission leak'; END IF;
 tok:=nasamat_private.new_session('__test__','q'); UPDATE nasamat_private.supervisor_sessions SET exp='2048-01-02' WHERE token_hash=nasamat_private.sess_hash(tok);
 BEGIN
 PERFORM public.nasamat_prize_save(tok,'2048-01-01',out->'wp'->>0,'gift',true,'');
 RAISE EXCEPTION 'wrong role allowed';
 EXCEPTION WHEN insufficient_privilege THEN NULL; END;
 tok:=nasamat_private.new_session('__test_super__','super'); UPDATE nasamat_private.supervisor_sessions SET exp='2048-01-02' WHERE token_hash=nasamat_private.sess_hash(tok);
 PERFORM public.nasamat_prize_save(tok,'2048-01-01',out->'wp'->>0,'gift',true,'test');
 IF NOT EXISTS(SELECT 1 FROM nasamat_private.prizes WHERE delivered) THEN RAISE EXCEPTION 'prize failed'; END IF;
 PERFORM public.nasamat_support(ticket,'login','طلب دعم تجريبي');
 IF jsonb_array_length(public.nasamat_support_mine(ticket))<>1 THEN RAISE EXCEPTION 'support failed'; END IF;
 IF jsonb_array_length(public.nasamat_support_mine(gen_random_uuid()))<>0 THEN RAISE EXCEPTION 'support privacy failed'; END IF;
 n:=nasamat_private.snapshot_backup();
 IF NOT EXISTS(SELECT 1 FROM nasamat_private.backup_snapshots WHERE id=n AND jsonb_array_length(payload->'participants')>=3) THEN RAISE EXCEPTION 'backup failed'; END IF;
 BEGIN PERFORM public.nasamat_verified_account(gen_random_uuid()); RAISE EXCEPTION 'unauthenticated account allowed';
 EXCEPTION WHEN insufficient_privilege THEN NULL; END;
END $tests$;
ROLLBACK;
