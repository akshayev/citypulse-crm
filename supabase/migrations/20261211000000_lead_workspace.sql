-- Phase 3: lead workspace + outreach (part 1 of 2: types, columns, constraints).
--
-- New stages: New → Contacted → Interested → Proposal sent → Negotiating → Won / Lost.
-- Postgres can't use enum values added in the same transaction, so every function
-- that names the new values lives in 20261211000100_lead_workspace_rpcs.sql.

-- ---------------------------------------------------------------------------
-- Stages
-- ---------------------------------------------------------------------------
DO $$
BEGIN
    IF EXISTS (SELECT 1 FROM pg_enum e JOIN pg_type t ON t.oid = e.enumtypid
               WHERE t.typname = 'lead_status' AND e.enumlabel = 'contacting') THEN
        ALTER TYPE lead_status RENAME VALUE 'contacting' TO 'contacted';
    END IF;
END $$;

ALTER TYPE lead_status ADD VALUE IF NOT EXISTS 'interested' AFTER 'contacted';
ALTER TYPE lead_status ADD VALUE IF NOT EXISTS 'proposal' AFTER 'interested';
ALTER TYPE lead_status ADD VALUE IF NOT EXISTS 'negotiating' AFTER 'proposal';

-- ---------------------------------------------------------------------------
-- Outreach fields on crm_leads
-- ---------------------------------------------------------------------------
ALTER TABLE crm_leads
    ADD COLUMN IF NOT EXISTS next_follow_up_at timestamptz,
    ADD COLUMN IF NOT EXISTS last_contacted_at timestamptz,
    ADD COLUMN IF NOT EXISTS last_outcome      text,
    ADD COLUMN IF NOT EXISTS lost_reason       text,
    ADD COLUMN IF NOT EXISTS lost_note         text,
    ADD COLUMN IF NOT EXISTS deal_value        numeric(12,2),
    ADD COLUMN IF NOT EXISTS closed_at         timestamptz;

ALTER TABLE crm_leads DROP CONSTRAINT IF EXISTS crm_leads_lost_reason_valid;
ALTER TABLE crm_leads ADD CONSTRAINT crm_leads_lost_reason_valid CHECK (
    lost_reason IS NULL OR lost_reason IN (
        'not_interested', 'too_expensive', 'has_provider', 'wrong_contact',
        'business_closed', 'do_not_contact', 'other'
    )
);
ALTER TABLE crm_leads DROP CONSTRAINT IF EXISTS crm_leads_lost_note_len;
ALTER TABLE crm_leads ADD CONSTRAINT crm_leads_lost_note_len
    CHECK (lost_note IS NULL OR char_length(lost_note) <= 500);
ALTER TABLE crm_leads DROP CONSTRAINT IF EXISTS crm_leads_deal_value_nonneg;
ALTER TABLE crm_leads ADD CONSTRAINT crm_leads_deal_value_nonneg
    CHECK (deal_value IS NULL OR deal_value >= 0);

-- Backfill: every Lost lead needs a reason before the rule below applies.
UPDATE crm_leads l
SET lost_reason = CASE
        WHEN EXISTS (SELECT 1 FROM dnc_registry d WHERE d.place_id = l.place_id)
            THEN 'do_not_contact'
        ELSE 'other'
    END
WHERE l.status = 'lost' AND l.lost_reason IS NULL;

UPDATE crm_leads SET closed_at = updated_at
WHERE status IN ('won', 'lost') AND closed_at IS NULL;

-- Every path into Lost (board, bulk, API, SQL) must say why.
ALTER TABLE crm_leads DROP CONSTRAINT IF EXISTS crm_leads_lost_needs_reason;
ALTER TABLE crm_leads ADD CONSTRAINT crm_leads_lost_needs_reason
    CHECK (status <> 'lost' OR lost_reason IS NOT NULL);

-- Keep stage-dependent fields consistent whoever changes the status:
-- closing sets closed_at and clears the follow-up; reopening clears closed_at
-- and the lost reason.
CREATE OR REPLACE FUNCTION crm_leads_stage_fields()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = public
AS $$
BEGIN
    IF NEW.status IN ('won', 'lost') THEN
        IF TG_OP = 'INSERT' OR OLD.status IS DISTINCT FROM NEW.status THEN
            NEW.closed_at := now();
        END IF;
        NEW.next_follow_up_at := NULL;
    ELSE
        NEW.closed_at := NULL;
        NEW.lost_reason := NULL;
        NEW.lost_note := NULL;
    END IF;
    RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS trg_crm_leads_stage_fields ON crm_leads;
CREATE TRIGGER trg_crm_leads_stage_fields
    BEFORE INSERT OR UPDATE OF status, next_follow_up_at, lost_reason ON crm_leads
    FOR EACH ROW
    EXECUTE FUNCTION crm_leads_stage_fields();

CREATE INDEX IF NOT EXISTS idx_crm_leads_follow_up
    ON crm_leads (next_follow_up_at)
    WHERE next_follow_up_at IS NOT NULL;
CREATE INDEX IF NOT EXISTS idx_crm_leads_last_contacted ON crm_leads (last_contacted_at DESC);
CREATE INDEX IF NOT EXISTS idx_crm_leads_created ON crm_leads (created_at DESC);

-- ---------------------------------------------------------------------------
-- Activity: outreach entries. Written only by log_lead_outcome (the insert
-- policy stays notes-only), so the log can't be forged.
-- ---------------------------------------------------------------------------
ALTER TABLE lead_activity DROP CONSTRAINT IF EXISTS lead_activity_type_check;
ALTER TABLE lead_activity ADD CONSTRAINT lead_activity_type_check CHECK (
    type IN ('note', 'status_change', 'pitch', 'assignment', 'call', 'whatsapp', 'visit')
);
