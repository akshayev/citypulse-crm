-- Invited people stay "invited" until they have chosen a password.

-- list_team — everyone, with status and workload. Admins only.
CREATE OR REPLACE FUNCTION list_team()
RETURNS TABLE (
    id uuid, full_name text, email text, role text, active boolean,
    cities text[], daily_cap integer, status text,
    invited_at timestamptz, last_sign_in_at timestamptz, created_at timestamptz,
    open_leads bigint, auto_today bigint, won_this_month bigint
)
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
#variable_conflict use_column
BEGIN
    IF NOT is_admin() THEN
        RAISE EXCEPTION 'Only admins can see the team.' USING ERRCODE = '42501';
    END IF;

    RETURN QUERY
    WITH b AS (
        SELECT (date_trunc('day', now() AT TIME ZONE 'Asia/Kolkata')
                    AT TIME ZONE 'Asia/Kolkata') AS day_start,
               (date_trunc('month', now() AT TIME ZONE 'Asia/Kolkata')
                    AT TIME ZONE 'Asia/Kolkata') AS month_start
    )
    SELECT p.id, p.full_name, coalesce(p.email, u.email)::text, p.role, p.active,
           p.cities, p.daily_cap,
           CASE WHEN NOT p.active THEN 'deactivated'
                WHEN u.email_confirmed_at IS NULL THEN 'invited'
                -- Opening the invite link confirms the email; they have joined
                -- only once the app has recorded a password.
                WHEN u.invited_at IS NOT NULL
                     AND coalesce(u.raw_user_meta_data->>'password_set', '') <> 'true' THEN 'invited'
                ELSE 'active' END,
           u.invited_at, u.last_sign_in_at, p.created_at,
           coalesce(w.open_leads, 0), coalesce(w.auto_today, 0), coalesce(w.won, 0)
    FROM profiles p
    JOIN auth.users u ON u.id = p.id
    CROSS JOIN b
    LEFT JOIN LATERAL (
        SELECT count(*) FILTER (WHERE l.status NOT IN ('won', 'lost')) AS open_leads,
               count(*) FILTER (WHERE l.assigned_via = 'auto' AND l.assigned_at >= b.day_start) AS auto_today,
               count(*) FILTER (WHERE l.status = 'won' AND l.closed_at >= b.month_start) AS won
        FROM crm_leads l
        WHERE l.assigned_to = p.id
    ) w ON true
    ORDER BY p.active DESC, (p.role = 'admin') DESC, lower(coalesce(p.full_name, p.email, u.email));
END;
$$;
