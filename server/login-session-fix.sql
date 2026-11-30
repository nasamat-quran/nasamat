CREATE OR REPLACE FUNCTION nasamat_private.new_session(p_acct text, p_role text)
RETURNS text LANGUAGE plpgsql SET search_path TO '' AS $function$
DECLARE v_token text := encode(extensions.gen_random_bytes(24), 'hex');
        v_acct text := coalesce(nullif(btrim(p_acct), ''), 'main');
BEGIN
  INSERT INTO nasamat_private.supervisor_sessions(token_hash, acct, role, exp)
  VALUES (nasamat_private.sess_hash(v_token), v_acct, coalesce(nullif(p_role,''), 'super'), now() + interval '18 hours');
  DELETE FROM nasamat_private.supervisor_sessions s
   WHERE s.acct = v_acct AND s.token_hash NOT IN (
     SELECT s2.token_hash FROM nasamat_private.supervisor_sessions s2
      WHERE s2.acct = v_acct ORDER BY s2.created_at DESC, s2.token_hash LIMIT 20);
  RETURN v_token;
END $function$;