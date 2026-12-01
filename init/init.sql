CREATE SCHEMA IF NOT EXISTS clinical;

CREATE TABLE IF NOT EXISTS clinical.studies (
    nct_id             TEXT PRIMARY KEY,
    brief_title        TEXT,
    official_title     TEXT,
    organization       TEXT,
    overall_status     TEXT,
    start_date         DATE,
    completion_date    DATE,
    study_type         TEXT,
    phases             TEXT[],
    allocation         TEXT,
    enrollment_count   INTEGER,
    enrollment_type    TEXT,
    lead_sponsor       TEXT,
    sponsor_class      TEXT,
    conditions         TEXT[],
    interventions      TEXT[],
    eligibility_sex    TEXT,
    minimum_age_years  NUMERIC(5,2),
    maximum_age_years  NUMERIC(5,2),
    has_results        BOOLEAN,
    loaded_at          TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE INDEX IF NOT EXISTS idx_studies_overall_status ON clinical.studies (overall_status);
